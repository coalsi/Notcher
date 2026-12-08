//
//  ClaudeUsageManager.swift
//  Notcher
//
//  Fetches Claude usage for the one signed-in account, for every display.
//
//  How polling behaves, and why:
//
//  1. Subscribers are tracked by token, each carrying its own interval, and the
//     poll runs at the *shortest* one.
//  2. Repeated failures back off exponentially; polling never stops for good.
//     A laptop sleeping through a few polls must not freeze the display.
//  3. The poll loop is a cancellable Task rather than a Timer, so it cannot be
//     orphaned by subscriber churn and leaves nothing behind when it stops.
//  4. A rejected request never deletes the stored session key. Only an explicit
//     Sign out clears the Keychain. Claude intermittently answers 401/403 to a
//     valid key — bot protection and rate limiting both look like this — and
//     discarding the credential on the first one forces the *same* key to be
//     entered again by hand.
//  5. A reply is used only if nothing has changed since it was asked for: a
//     slow one arriving after a sign-out, or after a newer request, is dropped.
//

import Foundation


/// A response the API rejected, keeping the status code so the cause is
/// distinguishable. Previously 401 and 403 collapsed into one error, which made
/// bot-protection and rate-limit responses indistinguishable from a genuinely
/// invalid session key.
enum ClaudeCredentials {
    /// Where the session key is kept in the Keychain. Not "claude-session":
    /// early builds left an item under that name whose access list belongs to
    /// a binary that no longer exists, so it can be neither read nor replaced
    /// without a prompt.
    static let account = "claude-session-v2"
}

enum ClaudeAPIError: LocalizedError, Equatable {
    /// The server rejected the session key.
    case unauthorized
    /// Refused without questioning the key — typically bot protection or rate
    /// limiting, and routinely transient.
    case forbidden
    case badStatus(Int)
    /// Answered, but not with usage: a sign-in page, an error document, or a
    /// shape this version does not know.
    case unreadable

    var errorDescription: String? {
        switch self {
        case .unauthorized:      return "Claude rejected the saved session key (401)"
        case .forbidden:         return "Claude refused the request (403)"
        case .badStatus(let c):  return "Claude returned HTTP \(c)"
        case .unreadable:        return "Claude sent a reply Notcher could not read"
        }
    }
}

// MARK: - Manager

@MainActor
final class ClaudeUsageManager: ObservableObject {
    static let shared = ClaudeUsageManager()

    @Published private(set) var isAuthenticated = false
    @Published private(set) var isLoading = false
    @Published private(set) var lastError: String?
    /// Claude is rejecting the saved key. The key is still stored — this only
    /// tells the UI that it may need refreshing.
    @Published private(set) var credentialRejected = false
    /// The key in use could not be written to the Keychain, so it will be gone
    /// when Notcher next starts.
    @Published private(set) var credentialUnsaved = false
    @Published private(set) var usageData = ClaudeUsageData()

    private var sessionCookie: String?
    private var organizationId: String?
    /// Counts requests and account changes. Whatever was asked for under an
    /// older count is out of date by the time it answers.
    private var generation = 0

    /// Active subscribers and their requested intervals.
    private var subscriptions: [UUID: TimeInterval] = [:]
    private var pollTask: Task<Void, Never>?
    private var consecutiveFailures = 0

    private static let organizationIdKey = "claudeOrganizationId"
    private static let maxBackoff: TimeInterval = 1800 // 30 minutes

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60
        config.waitsForConnectivity = true
        return URLSession(configuration: config)
    }()

    private init() {
        organizationId = UserDefaults.standard.string(forKey: Self.organizationIdKey)
        loadCredentialInBackground()
    }

    /// Read the stored session key off the main thread.
    ///
    /// Keychain reads can block on a system permission dialog: the item's ACL is
    /// tied to the app's code signature, so every rebuild of an ad-hoc-signed
    /// build triggers one. Doing this synchronously in `init` froze the entire
    /// app at launch — no menu bar icon, no notch — until the dialog was
    /// answered. Now the app starts normally and simply shows "Not signed in"
    /// until the read completes.
    private func loadCredentialInBackground() {
        let asked = generation
        Task { [weak self] in
            let data = await Task.detached(priority: .utility) {
                Keychain.load(account: ClaudeCredentials.account)
            }.value

            // Signing in or out while the read was blocked wins over it.
            guard let self, asked == self.generation else { return }
            guard let data,
                  let cookie = String(data: data, encoding: .utf8),
                  !cookie.isEmpty
            else {
                Log.shared.log(.info, "No stored Claude credential")
                return
            }

            self.sessionCookie = cookie
            self.isAuthenticated = true
            Log.shared.log(.info, "Claude credential loaded")
            self.restartPolling(reason: "credential loaded")
        }
    }

    // MARK: Subscriptions

    /// Register interest in usage data. Returns a token used to unsubscribe.
    @discardableResult
    func subscribe(interval: TimeInterval) -> UUID {
        let token = UUID()
        subscriptions[token] = interval
        restartPolling(reason: "subscriber added")
        return token
    }

    /// Update an existing subscriber's interval in place.
    func update(token: UUID, interval: TimeInterval) {
        guard subscriptions[token] != interval else { return }
        subscriptions[token] = interval
        restartPolling(reason: "interval changed")
    }

    func unsubscribe(_ token: UUID) {
        guard subscriptions.removeValue(forKey: token) != nil else { return }
        restartPolling(reason: "subscriber removed")
    }

    /// Shortest interval any subscriber asked for.
    private var effectiveInterval: TimeInterval {
        subscriptions.values.min() ?? 300
    }

    // MARK: Polling

    private func restartPolling(reason: String) {
        pollTask?.cancel()
        pollTask = nil

        guard isAuthenticated, !subscriptions.isEmpty else {
            let why = !isAuthenticated ? "not signed in" : "no notch visible"
            Log.shared.log(.debug, "Claude polling idle — \(why) [\(reason)]")
            return
        }

        let interval = effectiveInterval
        Log.shared.log(.info, "Claude polling every \(Int(interval))s (\(reason))")

        pollTask = Task { [weak self] in
            // Fetch immediately so a fresh subscriber is not left blank.
            await self?.fetch()

            while !Task.isCancelled {
                guard let self else { return }
                let delay = self.nextDelay(base: interval)
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                await self.fetch()
            }
        }
    }

    /// Normal interval, or an exponentially backed-off one after failures.
    /// Polling is never abandoned outright — it just slows down.
    private func nextDelay(base: TimeInterval) -> TimeInterval {
        guard consecutiveFailures > 0 else { return base }
        let backoff = base * pow(2.0, Double(min(consecutiveFailures, 6)))
        return min(backoff, Self.maxBackoff)
    }

    /// Fetch immediately and reset any backoff.
    func refreshNow() {
        consecutiveFailures = 0

        // With no visible notch there is no poll loop to restart, but the user
        // can still press Refresh from the settings window — honour it with a
        // one-off fetch rather than doing nothing.
        guard !subscriptions.isEmpty else {
            guard isAuthenticated else { return }
            Task { [weak self] in await self?.fetch() }
            return
        }

        restartPolling(reason: "manual refresh")
    }

    // MARK: Fetching

    private func fetch() async {
        guard let cookie = sessionCookie else { return }

        generation += 1
        let asked = generation
        isLoading = true

        do {
            let orgId: String
            if let known = organizationId {
                orgId = known
            } else {
                orgId = try await fetchOrganizationId(cookie: cookie)
                guard asked == generation else { return }
                organizationId = orgId
                UserDefaults.standard.set(orgId, forKey: Self.organizationIdKey)
            }

            let result = try await fetchUsage(cookie: cookie, orgId: orgId)
            guard asked == generation else { return }

            usageData = result
            if let spend = result.spend {
                SpendHistory.shared.record(spend)
            }
            lastError = nil
            credentialRejected = false
            isLoading = false

            if consecutiveFailures > 0 {
                Log.shared.log(.info, "Claude fetch recovered after \(consecutiveFailures) failure(s)")
                // The poll loop reads this before each wait, so the normal
                // cadence resumes by itself.
                consecutiveFailures = 0
            }
        } catch {
            guard asked == generation else { return }
            isLoading = false

            // Cancelled is not refused: polling was stopped or restarted
            // under the request.
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                return
            }

            consecutiveFailures += 1
            lastError = error.localizedDescription
            // A rejection is treated like any other failure: the key is kept
            // and polling backs off. See the note at the top of this file.
            credentialRejected = (error as? ClaudeAPIError) == .unauthorized
            Log.shared.log(
                .warn,
                "Claude fetch failed (\(consecutiveFailures)x): \(error.localizedDescription) — keeping the saved key, retrying in \(Int(nextDelay(base: effectiveInterval)))s"
            )
        }
    }

    private func authorizedRequest(_ url: URL, cookie: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("sessionKey=\(cookie)", forHTTPHeaderField: "Cookie")
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // Closer to what a browser sends. Does not change authentication, but
        // makes a plain URLSession request less likely to be answered with a
        // bot-protection 403 in the first place.
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.setValue("https://claude.ai", forHTTPHeaderField: "Origin")
        return request
    }

    private func fetchOrganizationId(cookie: String) async throws -> String {
        guard let url = URL(string: "https://claude.ai/api/organizations") else { throw URLError(.badURL) }

        let (data, response) = try await Self.session.data(for: authorizedRequest(url, cookie: cookie))
        try Self.validate(response)

        guard let json = try JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let uuid = json.first?["uuid"] as? String else {
            throw URLError(.cannotParseResponse)
        }
        return uuid
    }

    private func fetchUsage(cookie: String, orgId: String) async throws -> ClaudeUsageData {
        guard let url = URL(string: "https://claude.ai/api/organizations/\(orgId)/usage") else {
            throw URLError(.badURL)
        }

        var request = authorizedRequest(url, cookie: cookie)
        request.setValue("https://claude.ai/settings/usage", forHTTPHeaderField: "Referer")

        let (data, response) = try await Self.session.data(for: request)
        try Self.validate(response)
        return try Self.parseUsage(data)
    }

    private static func validate(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        switch http.statusCode {
        case 200...299: return
        case 401:       throw ClaudeAPIError.unauthorized
        case 403:       throw ClaudeAPIError.forbidden
        default:        throw ClaudeAPIError.badStatus(http.statusCode)
        }
    }

    /// At least one of these is in every usage payload, old shape or new.
    private static let usageKeys = ["limits", "five_hour", "seven_day", "extra_usage", "spend"]

    /// Parse the `/usage` payload.
    ///
    /// Prefers the `limits` array, which carries the API's own severity and
    /// active flag. Falls back to the older top-level windows when it is absent.
    /// Throws for anything that is not a usage payload at all, so a sign-in
    /// page served with a 200 counts as a failure rather than as "no usage".
    static func parseUsage(_ data: Data, now: Date = Date()) throws -> ClaudeUsageData {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              usageKeys.contains(where: { json[$0] != nil }) else {
            throw ClaudeAPIError.unreadable
        }

        var usage = ClaudeUsageData()
        usage.lastUpdated = now

        if let rawLimits = json["limits"] as? [[String: Any]], !rawLimits.isEmpty {
            usage.limits = rawLimits.enumerated().compactMap(parseLimit)
        } else {
            usage.limits = parseLegacyWindows(json)
        }

        usage.spend = parseSpend(json)
        usage.productBreakdown = parseBreakdown(json)
        usage.allowances = parseAllowances(json)
        return usage
    }

    private static func parseLimit(index: Int, raw: [String: Any]) -> UsageLimit? {
        guard let apiKind = raw["kind"] as? String else { return nil }

        let kind = UsageLimit.Kind(apiKind: apiKind)
        // Ignore caps the UI has no sensible heading for.
        guard kind != .other(apiKind) || apiKind.hasPrefix("weekly") else { return nil }

        let percent = (raw["percent"] as? NSNumber)?.doubleValue ?? 0
        let severity = UsageLimit.Severity(rawValue: raw["severity"] as? String ?? "") ?? .normal
        let resetsAt = (raw["resets_at"] as? String).flatMap(parseDate)
        let isActive = raw["is_active"] as? Bool ?? false

        // weekly_scoped identifies its model under scope.model.display_name.
        let scopedModel = ((raw["scope"] as? [String: Any])?["model"] as? [String: Any])?["display_name"] as? String

        let label: String
        switch kind {
        case .session: label = "Session"
        case .weekly:  label = "Weekly"
        case .model:   label = scopedModel ?? "Model"
        case .other:   label = scopedModel ?? apiKind.capitalized
        }

        return UsageLimit(
            id: "\(apiKind)-\(scopedModel ?? "")-\(index)",
            kind: kind,
            label: label,
            percent: percent,
            severity: severity,
            resetsAt: resetsAt,
            isActive: isActive
        )
    }

    /// Build limits from the pre-`limits` response shape.
    private static func parseLegacyWindows(_ json: [String: Any]) -> [UsageLimit] {
        func window(_ key: String) -> (Double, Date?)? {
            guard let dict = json[key] as? [String: Any] else { return nil }
            let percent = (dict["utilization"] as? NSNumber)?.doubleValue ?? 0
            let resets = (dict["resets_at"] as? String).flatMap(parseDate)
            return (percent, resets)
        }

        // Severity is absent in this shape, so derive it from the percentage.
        func severity(_ percent: Double) -> UsageLimit.Severity {
            if percent >= 90 { return .critical }
            if percent >= 75 { return .warning }
            return .normal
        }

        var result: [UsageLimit] = []

        if let (percent, resets) = window("five_hour") {
            result.append(UsageLimit(id: "session", kind: .session, label: "Session",
                                     percent: percent, severity: severity(percent),
                                     resetsAt: resets, isActive: false))
        }
        if let (percent, resets) = window("seven_day") {
            result.append(UsageLimit(id: "weekly", kind: .weekly, label: "Weekly",
                                     percent: percent, severity: severity(percent),
                                     resetsAt: resets, isActive: false))
        }
        for (key, label) in [("seven_day_opus", "Opus"), ("seven_day_sonnet", "Sonnet")] {
            guard let (percent, resets) = window(key), percent > 0 else { continue }
            result.append(UsageLimit(id: key, kind: .model, label: label,
                                     percent: percent, severity: severity(percent),
                                     resetsAt: resets, isActive: false))
        }

        return result
    }

    /// Extra-usage credit spend.
    ///
    /// Amounts are in minor units (cents) in both shapes. `extra_usage.used_credits`
    /// is already in cents despite being a float — an earlier version scaled it by
    /// 100 again and showed $139.19 as "$13919". A missing `limit` means the account
    /// has no spend cap, not a cap of zero.
    private static func parseSpend(_ json: [String: Any]) -> CreditSpend? {
        let extra = json["extra_usage"] as? [String: Any]

        if let spend = json["spend"] as? [String: Any],
           let used = spend["used"] as? [String: Any] {
            let limit = spend["limit"] as? [String: Any]
            return CreditSpend(
                usedMinor: (used["amount_minor"] as? NSNumber)?.intValue ?? 0,
                limitMinor: (limit?["amount_minor"] as? NSNumber)?.intValue,
                exponent: (used["exponent"] as? NSNumber)?.intValue ?? 2,
                isEnabled: spend["enabled"] as? Bool ?? false,
                disabledReason: spend["disabled_reason"] as? String,
                userDisabled: extra?["user_disabled"] as? Bool ?? false
            )
        }

        guard let extra else { return nil }
        return CreditSpend(
            usedMinor: Int(((extra["used_credits"] as? NSNumber)?.doubleValue ?? 0).rounded()),
            limitMinor: (extra["monthly_limit"] as? NSNumber)?.intValue,
            exponent: (extra["decimal_places"] as? NSNumber)?.intValue ?? 2,
            isEnabled: extra["is_enabled"] as? Bool ?? false,
            disabledReason: extra["disabled_reason"] as? String,
            userDisabled: extra["user_disabled"] as? Bool ?? false
        )
    }

    /// Any top-level window carrying a dollar limit. These appear under internal
    /// codenames, so they are matched by shape rather than by key.
    private static func parseAllowances(_ json: [String: Any]) -> [DollarAllowance] {
        json.compactMap { key, value -> DollarAllowance? in
            guard let dict = value as? [String: Any],
                  let limit = (dict["limit_dollars"] as? NSNumber)?.doubleValue, limit > 0 else { return nil }
            return DollarAllowance(
                id: key,
                usedDollars: (dict["used_dollars"] as? NSNumber)?.doubleValue ?? 0,
                limitDollars: limit,
                resetsAt: (dict["resets_at"] as? String).flatMap(parseDate)
            )
        }
        .sorted { $0.id < $1.id }
    }

    /// "This week's usage by product", as shown on claude.ai.
    private static func parseBreakdown(_ json: [String: Any]) -> [ProductShare] {
        guard let breakdown = json["seven_day_breakdown"] as? [String: Any],
              let rows = breakdown["rows"] as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard let key = row["key"] as? String,
                  let name = row["display_name"] as? String else { return nil }
            return ProductShare(id: key, name: name, percent: (row["percent"] as? NSNumber)?.doubleValue ?? 0)
        }
    }

    /// The API sometimes omits fractional seconds, so accept both forms.
    private static func parseDate(_ string: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(string))
            ?? (try? Date.ISO8601FormatStyle().parse(string))
    }

    // MARK: Authentication

    func signIn(sessionKey: String) {
        let trimmed = sessionKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return }

        // Signed in for this run either way; the menu says if it won't last.
        credentialUnsaved = !Keychain.save(account: ClaudeCredentials.account, data: data)
        generation += 1
        sessionCookie = trimmed
        organizationId = nil
        isAuthenticated = true
        consecutiveFailures = 0
        credentialRejected = false
        lastError = nil
        restartPolling(reason: "signed in")
    }

    func signOut() {
        Keychain.delete(account: ClaudeCredentials.account)
        UserDefaults.standard.removeObject(forKey: Self.organizationIdKey)
        generation += 1
        sessionCookie = nil
        organizationId = nil
        isAuthenticated = false
        isLoading = false
        usageData = ClaudeUsageData()
        consecutiveFailures = 0
        credentialRejected = false
        credentialUnsaved = false
        lastError = nil
        restartPolling(reason: "signed out")
    }
}
