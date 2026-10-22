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
        let parse = DateFormatter()
        parse.dateFormat = "yyyy-MM"
        parse.locale = Locale(identifier: "en_US_POSIX")
        guard let date = parse.date(from: month) else { return month }
        let show = DateFormatter()
        show.dateFormat = "LLLL yyyy"
        return show.string(from: date)
    }
}

@MainActor
final class SpendHistory: ObservableObject {
    static let shared = SpendHistory()

    /// Newest first.
    @Published private(set) var months: [MonthlySpend] = []

    /// Stored as a file rather than in UserDefaults so it survives a reset of
    /// the app's preferences and is easy to back up or inspect.
    private let fileURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Notcher", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("spend-history.json")
    }()

    private init() {
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? { () throws -> [MonthlySpend] in
               let decoder = JSONDecoder()
               decoder.dateDecodingStrategy = .iso8601
               return try decoder.decode([MonthlySpend].self, from: data)
           }() {
            months = saved.sorted { $0.month > $1.month }
        }
    }

    func record(_ spend: CreditSpend, at date: Date = Date()) {
        let key = Self.monthKey(for: date)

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
            try encoder.encode(months).write(to: fileURL, options: .atomic)
        } catch {
            Log.shared.log(.warn, "Could not save spend history: \(error.localizedDescription)")
        }
    }

    private static func monthKey(for date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: date)
    }
}
