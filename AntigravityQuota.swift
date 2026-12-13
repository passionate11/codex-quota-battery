import Darwin
import Foundation

enum AntigravityQuota {
    static let statusLineDirectory: URL = QuotaCLI.home
        .appendingPathComponent("Library/Application Support/local.codex-quota-battery", isDirectory: true)
    static let statusLineFile: URL = statusLineDirectory
        .appendingPathComponent("antigravity-statusline.json")

    private static let geminiBuckets: [(id: String, minutes: Int)] = [
        ("gemini-5h", 300),
        ("gemini-weekly", 10_080)
    ]

    struct StatusLineReading: Equatable {
        let quota: QuotaReading
        let updatedAt: Date
    }

    struct FileStamp: Equatable {
        let inode: UInt64
        let size: UInt64
        let mtimeSeconds: Int
        let mtimeNanoseconds: Int

        init(_ st: stat) {
            self.inode = st.st_ino
            self.size = st.st_size > 0 ? UInt64(st.st_size) : 0
            self.mtimeSeconds = st.st_mtimespec.tv_sec
            self.mtimeNanoseconds = st.st_mtimespec.tv_nsec
        }

        var modificationDate: Date {
            Date(timeIntervalSince1970: TimeInterval(mtimeSeconds) + TimeInterval(mtimeNanoseconds) / 1_000_000_000)
        }
    }

    private struct StatusLinePayload: Decodable {
        struct Bucket: Decodable {
            let remainingFraction: Double?
            let resetTime: String?
            let disabled: Bool?
        }

        let quota: [String: Bucket]?
        let updatedAt: String?
    }

    private struct UsageReport: Decodable {
        struct Command: Decodable {
            struct Usage: Decodable {
                struct Group: Decodable {
                    struct Bucket: Decodable {
                        let id: String
                        let remainingFraction: Double?
                        let resetTime: String?
                    }

                    let buckets: [Bucket]
                }

                let groups: [Group]
            }

            let name: String
            let data: Usage?
        }

        let status: String
        let command: Command?
    }

    static func statStatusLineFile() -> FileStamp? {
        var st = stat()
        guard Darwin.fstatat(AT_FDCWD, statusLineFile.path, &st, 0) == 0 else { return nil }
        return FileStamp(st)
    }

    static func readStatusLineCache() -> StatusLineReading? {
        readStatusLineCacheWithStamp()?.reading
    }

    /// Reads both file metadata (inode/size/nanosecond mtime) and content from the same open file descriptor
    /// so concurrent atomic replacements cannot pair old content with a newer file's stamp.
    static func readStatusLineCacheWithStamp() -> (reading: StatusLineReading, stamp: FileStamp)? {
        let fd = Darwin.open(statusLineFile.path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var st = stat()
        guard Darwin.fstat(fd, &st) == 0 else { return nil }
        let stamp = FileStamp(st)
        guard stamp.size > 0, stamp.size <= 1_048_576 else { return nil }

        var data = Data()
        data.reserveCapacity(Int(stamp.size))
        var buf = [UInt8](repeating: 0, count: 16_384)
        while true {
            let n = Darwin.read(fd, &buf, buf.count)
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 { break }
            data.append(buf, count: n)
            if data.count > 1_048_576 { return nil }
        }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let payload = try? decoder.decode(StatusLinePayload.self, from: data),
              let quota = payload.quota else { return nil }
        let windows = geminiBuckets.compactMap { id, minutes -> QuotaWindow? in
            guard let bucket = quota[id], bucket.disabled != true,
                  let fraction = bucket.remainingFraction, fraction.isFinite, (0...1).contains(fraction)
            else { return nil }
            return QuotaWindow(usedPercent: (1 - fraction) * 100,
                               windowDurationMins: minutes, resetsAt: parseISO8601(bucket.resetTime))
        }
        guard !windows.isEmpty else { return nil }
        let updatedAt = parseISO8601(payload.updatedAt) ?? stamp.modificationDate
        return (StatusLineReading(quota: QuotaReading(windows: windows), updatedAt: updatedAt), stamp)
    }

    static func read() throws -> QuotaReading {
        let executable = try QuotaCLI.executable(named: "agy")
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("quota-antigravity-\(UUID().uuidString)", isDirectory: true)
        let agents = directory.appendingPathComponent(".agents/agents", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        try """
        ---
        name: quota-reader
        description: Read Antigravity quota
        mainAgent: true
        subagent: false
        tools: []
        mcpServers: []
        ---
        Read the CLI quota report.
        """.write(to: agents.appendingPathComponent("quota-reader.md"), atomically: true, encoding: .utf8)

        let cli = Process()
        let output = Pipe()
        cli.executableURL = executable
        cli.arguments = ["-p", "/usage", "--output-format", "json", "--print-timeout", "35s",
                         "--agent", "quota-reader", "--settings", #"{"disableSlashCommands":false}"#]
        cli.currentDirectoryURL = directory
        cli.standardInput = FileHandle.nullDevice
        cli.standardOutput = output
        cli.standardError = FileHandle.nullDevice

        // Run agy itself, with its local Google login and the user's network settings.
        let inherited = ProcessInfo.processInfo.environment
        let forwarded = Set(["USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL",
                             "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY"])
        var environment = inherited.filter { forwarded.contains($0.key.uppercased()) }
        environment["HOME"] = QuotaCLI.home.path
        environment["PATH"] = QuotaCLI.paths.joined(separator: ":")
        environment["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
        cli.environment = environment

        let completed = DispatchSemaphore(value: 0)
        cli.terminationHandler = { _ in completed.signal() }
        try cli.run()
        QuotaCLI.registerProcess(cli)
        try? output.fileHandleForWriting.close()
        defer {
            try? output.fileHandleForReading.close()
            QuotaCLI.stopProcess(cli)
            QuotaCLI.unregisterProcess(cli)
        }

        let deadline = ProcessInfo.processInfo.systemUptime + 45
        let data = try readOutput(from: output.fileHandleForReading, until: deadline)
        let remainingTime = max(0, deadline - ProcessInfo.processInfo.systemUptime)
        guard completed.wait(timeout: .now() + remainingTime) == .success,
              cli.terminationStatus == 0 else { throw QuotaError.unavailable }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let report = try decoder.decode(UsageReport.self, from: data)
        guard report.status == "SUCCESS", let command = report.command, command.name == "usage",
              let data = command.data else { throw QuotaError.unavailable }
        let buckets = data.groups.flatMap(\.buckets)
        let windows = geminiBuckets.compactMap { id, minutes -> QuotaWindow? in
            guard let bucket = buckets.first(where: { $0.id == id }),
                  let fraction = bucket.remainingFraction, fraction.isFinite, (0...1).contains(fraction)
            else { return nil }
            return QuotaWindow(usedPercent: (1 - fraction) * 100,
                               windowDurationMins: minutes, resetsAt: parseISO8601(bucket.resetTime))
        }
        guard !windows.isEmpty else { throw QuotaError.unavailable }
        return QuotaReading(windows: windows)
    }

    private static let isoLock = NSLock()
    private static let isoWithFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoBasic: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func parseISO8601(_ value: String?) -> Date? {
        guard let value, !value.isEmpty, !value.hasPrefix("1970-01-01") else { return nil }
        isoLock.lock()
        defer { isoLock.unlock() }
        if let date = isoWithFrac.date(from: value) {
            return date == Date(timeIntervalSince1970: 0) ? nil : date
        }
        let date = isoBasic.date(from: value)
        return date == Date(timeIntervalSince1970: 0) ? nil : date
    }

    private static func readOutput(from reader: FileHandle, until deadline: TimeInterval) throws -> Data {
        var output = Data()
        var chunk = [UInt8](repeating: 0, count: 16_384)
        while ProcessInfo.processInfo.systemUptime < deadline {
            let timeout = max(0, deadline - ProcessInfo.processInfo.systemUptime)
            var descriptor = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, Int32((timeout * 1_000).rounded(.up)))
            if ready < 0 && errno == EINTR { continue }
            guard ready > 0 else { break }
            let count = Darwin.read(reader.fileDescriptor, &chunk, chunk.count)
            if count < 0 && errno == EINTR { continue }
            if count == 0 { return output }
            guard count > 0, output.count + count <= 1_048_576 else { break }
            output.append(chunk, count: count)
        }
        throw QuotaError.unavailable
    }
}

final class AntigravityStatusLineWatcher {
    private static let debounceInterval: DispatchTimeInterval = .milliseconds(1200)
    private static let maxDebounceDelay: UInt64 = 3_000_000_000 // 3.0s cap to prevent starvation

    private let queue = DispatchQueue(label: "local.codex-quota-battery.antigravity-watcher", qos: .utility)
    private let onUpdate: (AntigravityQuota.StatusLineReading) -> Void
    private var source: DispatchSourceFileSystemObject?
    private var pendingCheck: DispatchWorkItem?
    private var firstPendingEventNanos: UInt64?
    private var lastReading: AntigravityQuota.StatusLineReading?
    private var lastFileStamp: AntigravityQuota.FileStamp?

    init(initialState: (reading: AntigravityQuota.StatusLineReading, stamp: AntigravityQuota.FileStamp)? = nil,
         onUpdate: @escaping (AntigravityQuota.StatusLineReading) -> Void) {
        self.onUpdate = onUpdate
        self.lastReading = initialState?.reading
        self.lastFileStamp = initialState?.stamp
        startWatching()
        // Re-check once after registering the directory watch so writes during startup are never missed
        checkNow()
    }

    deinit {
        pendingCheck?.cancel()
        source?.cancel()
    }

    func checkNow() {
        queue.async { [weak self] in
            self?.pendingCheck?.cancel()
            self?.pendingCheck = nil
            self?.firstPendingEventNanos = nil
            self?.emitIfChanged()
        }
    }

    private func startWatching() {
        let directory = AntigravityQuota.statusLineDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fd = open(directory.path, O_EVTONLY)
        guard fd >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .extend, .attrib],
            queue: queue
        )
        source.setEventHandler { [weak self] in
            self?.scheduleCheck()
        }
        source.setCancelHandler {
            close(fd)
        }
        self.source = source
        source.resume()
    }

    private func scheduleCheck() {
        let now = DispatchTime.now()
        let firstNanos = firstPendingEventNanos ?? now.uptimeNanoseconds
        firstPendingEventNanos = firstNanos
        let maxDeadline = DispatchTime(uptimeNanoseconds: firstNanos &+ Self.maxDebounceDelay)
        let debounced = now + Self.debounceInterval
        let deadline = debounced < maxDeadline ? debounced : maxDeadline

        pendingCheck?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.pendingCheck = nil
            self?.firstPendingEventNanos = nil
            self?.emitIfChanged()
        }
        pendingCheck = work
        queue.asyncAfter(deadline: deadline, execute: work)
    }

    private func emitIfChanged() {
        // Fast single-stat check so writes to sibling files (quota-history.json / jsonl) skip JSON decode completely!
        guard let currentStamp = AntigravityQuota.statStatusLineFile() else { return }
        if currentStamp == lastFileStamp && lastReading != nil {
            return
        }
        guard let (reading, readStamp) = AntigravityQuota.readStatusLineCacheWithStamp() else {
            // Do not advance lastFileStamp on transient read/decode failures so next check retries
            return
        }
        lastFileStamp = readStamp
        guard reading != lastReading else { return }
        lastReading = reading
        onUpdate(reading)
    }
}
