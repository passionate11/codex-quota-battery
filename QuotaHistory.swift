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

    private let ioQueue = DispatchQueue(label: "local.codex-quota-battery.history-io", qos: .utility)
    private var series: [String: [WeeklyQuotaPoint]] = [:]
    private var pendingSaveWork: DispatchWorkItem?
    private var saveGeneration: UInt64 = 0
    private var persistedGeneration: UInt64 = 0
    private var lastLogOffset: UInt64 = 0
    private var lastLogInode: UInt64 = 0
    private var lastLogMtime: Date?

    init() {
        load()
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
            scheduleSave()
        }
        return changed
    }

    func flushSync() {
        pendingSaveWork?.cancel()
        pendingSaveWork = nil
        if persistedGeneration < saveGeneration {
            let gen = saveGeneration
            let snapshot = series
            var wrote = false
            ioQueue.sync {
                wrote = Self.writeSnapshot(snapshot)
            }
            if wrote {
                persistedGeneration = gen
            }
        } else {
            ioQueue.sync {}
        }
    }

    @discardableResult
    func ingestAntigravityLog() -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: Self.antigravityLogFile.path) else {
            return false
        }
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let inode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        let mtime = attrs[.modificationDate] as? Date
        if inode == lastLogInode && size == lastLogOffset && mtime == lastLogMtime {
            return false
        }

        // Incremental tail read: seek directly to previous byte offset unless file rotated/truncated!
        var readOffset: UInt64 = (inode == lastLogInode && size >= lastLogOffset) ? lastLogOffset : 0
        guard let fh = try? FileHandle(forReadingFrom: Self.antigravityLogFile) else { return false }
        defer { try? fh.close() }
        if readOffset > 0 {
            try? fh.seek(toOffset: readOffset)
        }
        let rawData: Data
        do {
            rawData = try fh.readToEnd() ?? Data()
        } catch {
            // Do not advance offset on I/O failure so a later read retries
            return false
        }
        guard !rawData.isEmpty else {
            lastLogOffset = size
            lastLogInode = inode
            lastLogMtime = mtime
            return false
        }
        // Only advance offset past the last complete newline so partial writes aren't skipped
        guard let lastNL = rawData.lastIndex(of: 0x0A) else {
            return false
        }
        let endIdx = rawData.index(after: lastNL)
        let bytesToParse = rawData[..<endIdx]
        readOffset += UInt64(bytesToParse.count)
        lastLogOffset = readOffset
        lastLogInode = inode
        lastLogMtime = mtime

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        var anyChanged = false
        let cutoff = Date().addingTimeInterval(-Self.retentionSeconds)

        var lineStart = bytesToParse.startIndex
        while lineStart < bytesToParse.endIndex {
            let lineEnd = bytesToParse[lineStart...].firstIndex(of: 0x0A) ?? bytesToParse.endIndex
            var trimEnd = lineEnd
            if trimEnd > lineStart && bytesToParse[bytesToParse.index(before: trimEnd)] == 0x0D {
                trimEnd = bytesToParse.index(before: trimEnd)
            }
            let nextStart = lineEnd < bytesToParse.endIndex ? bytesToParse.index(after: lineEnd) : bytesToParse.endIndex
            defer { lineStart = nextStart }

            guard trimEnd > lineStart else { continue }
            let lineData = bytesToParse[lineStart..<trimEnd]
            guard let entry = try? decoder.decode(LogEntry.self, from: lineData),
                  let ts = entry.ts, ts > 0,
                  let weekly = entry.quota?["gemini-weekly"],
                  weekly.disabled != true,
                  let fraction = weekly.remainingFraction,
                  fraction.isFinite, (0...1).contains(fraction) else { continue }
            let timestamp = Date(timeIntervalSince1970: ts)
            guard timestamp >= cutoff else { continue }
            let remaining = min(100, max(0, fraction * 100))
            let hasFiveHour = entry.quota?["gemini-5h"].map { b in
                b.disabled != true && b.remainingFraction != nil
            } ?? false
            // Skip transient phantom 100% placeholders missing gemini-5h while current cycle is still active
            if remaining >= 99.9 && !hasFiveHour,
               let prev = series["antigravity"]?.last(where: { $0.timestamp <= timestamp }),
               let prevReset = prev.resetsAt,
               prevReset > timestamp.addingTimeInterval(60),
               prev.remaining < 99.5 {
                continue
            }
            let point = WeeklyQuotaPoint(
                timestamp: timestamp,
                remaining: remaining,
                resetsAt: AntigravityQuota.parseISO8601(weekly.resetTime)
            )
            if insertPoint(point, into: "antigravity") {
                anyChanged = true
            }
        }

        if anyChanged {
            prune(sourceKey: "antigravity", referenceDate: Date())
            scheduleSave()
        }
        return anyChanged
    }

    private func insertPoint(_ point: WeeklyQuotaPoint, into sourceKey: String) -> Bool {
        Self.insertPoint(point, into: &series[sourceKey, default: []])
    }

    private static func insertPoint(_ point: WeeklyQuotaPoint, into list: inout [WeeklyQuotaPoint]) -> Bool {
        // Fast path: appending chronologically at the end (mutates in-place without CoW copy)
        if let last = list.last, point.timestamp >= last.timestamp {
            if isStaleBounce(point, after: last) || isDuplicate(point, relativeTo: last) {
                return false
            }
            list.append(point)
            return true
        }

        // Historical/out-of-order insertion via binary search (upper bound on timestamp)
        var lo = 0
        var hi = list.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if list[mid].timestamp <= point.timestamp {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        let index = lo
        if index > 0 && (isStaleBounce(point, after: list[index - 1]) || isDuplicate(point, relativeTo: list[index - 1])) {
            return false
        }
        if index < list.count && isStaleBounce(list[index], after: point) {
            return false
        }
        if index < list.count && abs(list[index].timestamp.timeIntervalSince(point.timestamp)) <= 1
            && abs(list[index].remaining - point.remaining) < minRemainingDelta
            && resetsMatch(list[index].resetsAt, point.resetsAt) {
            return false
        }
        list.insert(point, at: index)
        return true
    }

    /// Within the exact same weekly cycle (`resetsAt`), remaining quota cannot go upward;
    /// an upward jump with identical `resetsAt` comes from another stale idle CLI session.
    private static func isStaleBounce(_ incoming: WeeklyQuotaPoint, after previous: WeeklyQuotaPoint) -> Bool {
        guard let prevReset = previous.resetsAt, let nextReset = incoming.resetsAt,
              abs(prevReset.timeIntervalSince(nextReset)) <= 60 else {
            return false
        }
        return incoming.remaining > previous.remaining + minRemainingDelta
    }

    private static func isDuplicate(_ incoming: WeeklyQuotaPoint, relativeTo previous: WeeklyQuotaPoint) -> Bool {
        let elapsed = incoming.timestamp.timeIntervalSince(previous.timestamp)
        let remainingChanged = abs(incoming.remaining - previous.remaining) >= minRemainingDelta
        let resetChanged = !resetsMatch(incoming.resetsAt, previous.resetsAt)
        if remainingChanged || resetChanged {
            return false
        }
        return elapsed < heartbeatInterval
    }

    private static func resetsMatch(_ lhs: Date?, _ rhs: Date?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): true
        case let (a?, b?): abs(a.timeIntervalSince(b)) <= 60
        default: false
        }
    }

    private func prune(sourceKey: String, referenceDate: Date) {
        guard series[sourceKey] != nil else { return }
        Self.prune(&series[sourceKey, default: []], referenceDate: referenceDate)
    }

    private static func prune(_ list: inout [WeeklyQuotaPoint], referenceDate: Date) {
        guard !list.isEmpty else { return }
        let cutoff = referenceDate.addingTimeInterval(-retentionSeconds)
        if list[0].timestamp < cutoff {
            if let keepFrom = list.firstIndex(where: { $0.timestamp >= cutoff }) {
                list.removeFirst(keepFrom)
            } else {
                list.removeAll(keepingCapacity: true)
            }
        }
        if list.count > maxPointsPerSource {
            list.removeFirst(list.count - maxPointsPerSource)
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: Self.historyFile) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        if var decoded = try? decoder.decode([String: [WeeklyQuotaPoint]].self, from: data) {
            for key in decoded.keys {
                if let list = decoded[key], list.count >= 2 {
                    var sorted = true
                    for i in 1..<list.count where list[i].timestamp < list[i - 1].timestamp {
                        sorted = false
                        break
                    }
                    if !sorted {
                        decoded[key]?.sort { $0.timestamp < $1.timestamp }
                    }
                }
            }
            series = decoded
        }
    }

    private func scheduleSave() {
        saveGeneration &+= 1
        pendingSaveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingSaveWork = nil
            guard self.persistedGeneration < self.saveGeneration else { return }
            let gen = self.saveGeneration
            let snapshot = self.series
            self.ioQueue.async { [weak self] in
                if Self.writeSnapshot(snapshot) {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, gen > self.persistedGeneration else { return }
                        self.persistedGeneration = gen
                    }
                }
            }
        }
        pendingSaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    @discardableResult
    private static func writeSnapshot(_ snapshot: [String: [WeeklyQuotaPoint]]) -> Bool {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(snapshot) else { return false }
        do {
            try data.write(to: historyFile, options: .atomic)
            return true
        } catch {
            do {
                try FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
                try data.write(to: historyFile, options: .atomic)
                return true
            } catch {
                return false
            }
        }
    }
}
