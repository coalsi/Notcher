//
//  SpendHistory.swift
//  Notcher
//
//  Monthly totals of extra-usage credit spend, recorded locally.
//
//  The usage API only reports the current month, so history has to be kept
//  here: every successful fetch records the amount against its calendar month,
//  keeping the highest value seen. Spend only grows within a billing month, so
//  the maximum is the month's total. Recording started when this was added —
//  earlier months cannot be recovered.
//
//  Months are UTC months, the same wherever the Mac is: bucketing by local
//  time would file the last hours of one month's total under the next.
//

import Foundation

struct MonthlySpend: Codable, Identifiable, Equatable, Sendable {
    /// "2026-10"
    let month: String
    var usedMinor: Int
    var exponent: Int
    var lastUpdated: Date

    var id: String { month }

    var amountText: String {
        let value = Double(usedMinor) / pow(10.0, Double(exponent))
        return String(format: "$%.2f", value)
    }

    /// "October 2026"
    var title: String {
        let parts = month.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2,
              let date = Self.calendar.date(from: DateComponents(year: parts[0], month: parts[1])) else { return month }
        var style = Date.FormatStyle.dateTime.month(.wide).year()
        style.timeZone = Self.calendar.timeZone
        return date.formatted(style)
    }

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    /// The key of the month `date` falls in.
    static func key(for date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0)
    }
}

@MainActor
final class SpendHistory: ObservableObject {
    /// Stored as a file rather than in UserDefaults so it survives a reset of
    /// the app's preferences and is easy to back up or inspect.
    static let shared = SpendHistory(
        fileURL: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Notcher/spend-history.json")
    )

    /// Newest first.
    @Published private(set) var months: [MonthlySpend] = []

    private let fileURL: URL

    init(fileURL: URL) {
        self.fileURL = fileURL
        guard let data = try? Data(contentsOf: fileURL) else { return }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            months = try decoder.decode([MonthlySpend].self, from: data).sorted { $0.month > $1.month }
        } catch {
            // The next save would replace a file that may still hold months
            // of history a person could recover. Keep it, out of the way.
            let aside = fileURL.deletingPathExtension().appendingPathExtension("unreadable.json")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: fileURL, to: aside)
            Log.shared.log(.warn, "Spend history could not be read (\(error.localizedDescription)) — kept as \(aside.lastPathComponent)")
        }
    }

    func record(_ spend: CreditSpend, at date: Date = Date()) {
        let key = MonthlySpend.key(for: date)

        if let index = months.firstIndex(where: { $0.month == key }) {
            // Only ever grows within a month; ignore a lower reading.
            guard spend.usedMinor > months[index].usedMinor else { return }
            months[index].usedMinor = spend.usedMinor
            months[index].exponent = spend.exponent
            months[index].lastUpdated = date
        } else {
            months.insert(
                MonthlySpend(month: key, usedMinor: spend.usedMinor, exponent: spend.exponent, lastUpdated: date),
                at: 0
            )
            months.sort { $0.month > $1.month }
        }
        save()
    }

    private func save() {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try encoder.encode(months).write(to: fileURL, options: .atomic)
        } catch {
            Log.shared.log(.warn, "Could not save spend history: \(error.localizedDescription)")
        }
    }
}
