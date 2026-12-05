import Foundation

enum WeeklyTrendRange: String, Codable, Equatable {
    case day = "24h"
    case week = "7d"
}

struct WeeklyQuotaPoint: Codable, Equatable {
    let timestamp: Date
    let remaining: Double
    let resetsAt: Date?
}

struct WeeklyTrendData: Equatable {
    let points: [WeeklyQuotaPoint]
    let currentRemaining: Double
    let resetsAt: Date?
    let now: Date
    let range: WeeklyTrendRange
}

final class QuotaHistoryStore {
    static let storageDirectory: URL = QuotaCLI.home
        .appendingPathComponent("Library/Application Support/local.codex-quota-battery", isDirectory: true)
    static let historyFile: URL = storageDirectory
        .appendingPathComponent("quota-history.json")
    static let antigravityLogFile: URL = storageDirectory
        .appendingPathComponent("antigravity-history.jsonl")

    private static let retentionSeconds: TimeInterval = 30 * 86_400
    private static let maxPointsPerSource = 2_500
    private static let heartbeatInterval: TimeInterval = 900
    private static let minRemainingDelta = 0.05

    private struct LogEntry: Decodable {
        struct Bucket: Decodable {
            let remainingFraction: Double?
            let resetTime: String?
            let disabled: Bool?
        }

        let ts: TimeInterval?
        let quota: [String: Bucket]?
    }

    private var series: [String: [WeeklyQuotaPoint]] = [:]
    private var lastLogSize: UInt64 = 0
    private var lastLogMtime: Date?

    init() {
        load()
        _ = ingestAntigravityLog()
    }

    func points(for sourceKey: String) -> [WeeklyQuotaPoint] {
        series[sourceKey] ?? []
    }

    @discardableResult
    func record(sourceKey: String, window: QuotaWindow, at timestamp: Date) -> Bool {
        guard window.windowDurationMins == 10_080 else { return false }
        let remaining = window.remaining
        guard remaining.isFinite, (0...100).contains(remaining) else { return false }
        let changed = insertPoint(WeeklyQuotaPoint(timestamp: timestamp, remaining: remaining, resetsAt: window.resetsAt),
                                  into: sourceKey)
        if changed {
            prune(sourceKey: sourceKey, referenceDate: max(Date(), timestamp))
            save()
        }
        return changed
    }

    @discardableResult
    func ingestAntigravityLog() -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: Self.antigravityLogFile.path) else {
            return false
        }
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let mtime = attrs[.modificationDate] as? Date
        if size == lastLogSize && mtime == lastLogMtime {
            return false
        }
        guard let data = try? Data(contentsOf: Self.antigravityLogFile),
              let content = String(data: data, encoding: .utf8) else {
            return false
        }
        lastLogSize = size
        lastLogMtime = mtime

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        var anyChanged = false
        let cutoff = Date().addingTimeInterval(-Self.retentionSeconds)

        for rawLine in content.split(whereSeparator: \.isNewline) {
            guard let lineData = rawLine.data(using: .utf8),
                  let entry = try? decoder.decode(LogEntry.self, from: lineData),
                  let ts = entry.ts, ts > 0,
                  let weekly = entry.quota?["gemini-weekly"],
                  weekly.disabled != true,
                  let fraction = weekly.remainingFraction,
                  fraction.isFinite, (0...1).contains(fraction) else { continue }
            let timestamp = Date(timeIntervalSince1970: ts)
            guard timestamp >= cutoff else { continue }
            let point = WeeklyQuotaPoint(
                timestamp: timestamp,
                remaining: min(100, max(0, fraction * 100)),
                resetsAt: Self.parseISO8601(weekly.resetTime)
            )
            if insertPoint(point, into: "antigravity") {
                anyChanged = true
            }
        }

        if anyChanged {
            prune(sourceKey: "antigravity", referenceDate: Date())
            save()
        }
        return anyChanged
    }

    private func insertPoint(_ point: WeeklyQuotaPoint, into sourceKey: String) -> Bool {
        var list = series[sourceKey] ?? []

        // Fast path: appending chronologically at the end
        if let last = list.last, point.timestamp >= last.timestamp {
            if isStaleBounce(point, after: last) || isDuplicate(point, relativeTo: last) {
                return false
            }
            list.append(point)
            series[sourceKey] = list
            return true
        }

        // Historical/out-of-order insertion (e.g. backfilling from passive JSONL log)
        let index = list.firstIndex { $0.timestamp > point.timestamp } ?? list.count
        if index > 0 && (isStaleBounce(point, after: list[index - 1]) || isDuplicate(point, relativeTo: list[index - 1])) {
            return false
        }
        if index < list.count && isStaleBounce(list[index], after: point) {
            return false
        }
        if index < list.count && abs(list[index].timestamp.timeIntervalSince(point.timestamp)) <= 1
            && abs(list[index].remaining - point.remaining) < Self.minRemainingDelta
            && resetsMatch(list[index].resetsAt, point.resetsAt) {
            return false
        }
        list.insert(point, at: index)
        series[sourceKey] = list
        return true
    }

    /// Within the exact same weekly cycle (`resetsAt`), remaining quota cannot go upward;
    /// an upward jump with identical `resetsAt` comes from another stale idle CLI session.
    private func isStaleBounce(_ incoming: WeeklyQuotaPoint, after previous: WeeklyQuotaPoint) -> Bool {
        guard let prevReset = previous.resetsAt, let nextReset = incoming.resetsAt,
              abs(prevReset.timeIntervalSince(nextReset)) <= 60 else {
            return false
        }
        return incoming.remaining > previous.remaining + Self.minRemainingDelta
    }

    private func isDuplicate(_ incoming: WeeklyQuotaPoint, relativeTo previous: WeeklyQuotaPoint) -> Bool {
        let elapsed = incoming.timestamp.timeIntervalSince(previous.timestamp)
        let remainingChanged = abs(incoming.remaining - previous.remaining) >= Self.minRemainingDelta
        let resetChanged = !resetsMatch(incoming.resetsAt, previous.resetsAt)
        if remainingChanged || resetChanged {
            return false
        }
        return elapsed < Self.heartbeatInterval
    }

    private func resetsMatch(_ lhs: Date?, _ rhs: Date?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): true
        case let (a?, b?): abs(a.timeIntervalSince(b)) <= 60
        default: false
        }
    }

    private func prune(sourceKey: String, referenceDate: Date) {
        guard var list = series[sourceKey] else { return }
        let cutoff = referenceDate.addingTimeInterval(-Self.retentionSeconds)
        list.removeAll { $0.timestamp < cutoff }
        if list.count > Self.maxPointsPerSource {
            list.removeFirst(list.count - Self.maxPointsPerSource)
        }
        series[sourceKey] = list
    }

    private func load() {
        guard let data = try? Data(contentsOf: Self.historyFile) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        if let decoded = try? decoder.decode([String: [WeeklyQuotaPoint]].self, from: data) {
            series = decoded
        }
    }

    private func save() {
        try? FileManager.default.createDirectory(at: Self.storageDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(series) else { return }
        try? data.write(to: Self.historyFile, options: .atomic)
    }

    private static func parseISO8601(_ value: String?) -> Date? {
        guard let value, !value.isEmpty, !value.hasPrefix("1970-01-01") else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        let date = formatter.date(from: value)
        return date == Date(timeIntervalSince1970: 0) ? nil : date
    }
}
