import Darwin
import Foundation

struct QuotaWindow: Codable, Equatable {
    let usedPercent: Double
    let windowDurationMins: Int?
    let resetsAt: Date?

    var remaining: Double { min(100, max(0, 100 - usedPercent)) }
    var percent: Int { Int(remaining.rounded()) }

    var name: String {
        switch windowDurationMins {
        case 300: "5 小时额度"
        case 10_080: "周额度"
        default: "额度"
        }
    }
}

struct QuotaReading: Codable, Equatable {
    let windows: [QuotaWindow]

    var remaining: Double { windows.map(\.remaining).min() ?? 0 }
    var percent: Int { Int(remaining.rounded(.down)) }

    func window(minutes: Int) -> QuotaWindow? {
        windows.first { $0.windowDurationMins == minutes }
    }
}

enum QuotaCLI {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let paths = [home.appendingPathComponent(".local/bin").path, "/opt/homebrew/bin",
                        "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
    private static let processLock = NSLock()
    private static var activeProcesses: [ObjectIdentifier: Process] = [:]

    static func executable(named name: String) throws -> URL {
        for path in paths {
            let executable = URL(fileURLWithPath: path).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: executable.path) { return executable }
        }
        throw QuotaError.cliMissing
    }

    static func registerProcess(_ process: Process) {
        processLock.lock()
        activeProcesses[ObjectIdentifier(process)] = process
        processLock.unlock()
    }

    static func unregisterProcess(_ process: Process) {
        processLock.lock()
        activeProcesses.removeValue(forKey: ObjectIdentifier(process))
        processLock.unlock()
    }

    static func terminateAllProcesses() {
        processLock.lock()
        let processes = Array(activeProcesses.values)
        activeProcesses.removeAll()
        processLock.unlock()
        for process in processes {
            stopProcess(process)
        }
    }

    static func stopProcess(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        for _ in 0..<10 {
            guard process.isRunning else { return }
            usleep(20_000)
        }
        if process.isRunning {
            let pid = process.processIdentifier
            if pid > 0 {
                _ = kill(pid, SIGKILL)
                for _ in 0..<5 {
                    guard process.isRunning else { return }
                    usleep(20_000)
                }
            }
        }
    }
}

enum CodexQuota {
    private static let homeLock = NSLock()
    private static var preferredCodexHome: String?

    private struct Limits: Decodable {
        let primary: QuotaWindow?
        let secondary: QuotaWindow?

        var windows: [QuotaWindow] { [primary, secondary].compactMap { $0 } }
    }

    private struct Response: Decodable {
        struct Result: Decodable {
            let rateLimits: Limits?
            let rateLimitsByLimitId: [String: Limits]?
        }

        let result: Result?
    }

    private struct AttemptResult {
        let reading: QuotaReading?
        let reportedCodexHome: String?
    }

    static func read() throws -> QuotaReading {
        let executable = try QuotaCLI.executable(named: "codex")
        let explicitHome = ProcessInfo.processInfo.environment["CODEX_HOME"]
        let defaultCodexHome = QuotaCLI.home.appendingPathComponent(".codex").standardizedFileURL.path

        var attemptedDefaultHome = false
        if explicitHome == nil, let cachedHome = getPreferredCodexHome() {
            attemptedDefaultHome = (cachedHome == defaultCodexHome)
            let cachedAttempt = try readOnce(executable: executable, codexHomeOverride: cachedHome)
            if let reading = cachedAttempt.reading {
                return reading
            }
            setPreferredCodexHome(nil)
        }

        let primary = try readOnce(executable: executable, codexHomeOverride: nil)
        if let reading = primary.reading {
            return reading
        }

        // If a local wrapper redirected CODEX_HOME away from ~/.codex (e.g. an API profile whose
        // ChatGPT token expired), fall back once to the standard ~/.codex home when present.
        if explicitHome == nil, !attemptedDefaultHome, FileManager.default.fileExists(atPath: defaultCodexHome) {
            let reportedPath = primary.reportedCodexHome.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
            if reportedPath != defaultCodexHome {
                let fallback = try readOnce(executable: executable, codexHomeOverride: defaultCodexHome)
                if let reading = fallback.reading {
                    setPreferredCodexHome(defaultCodexHome)
                    return reading
                }
            }
        }

        throw QuotaError.unavailable
    }

    private static func getPreferredCodexHome() -> String? {
        homeLock.lock()
        defer { homeLock.unlock() }
        return preferredCodexHome
    }

    private static func setPreferredCodexHome(_ value: String?) {
        homeLock.lock()
        preferredCodexHome = value
        homeLock.unlock()
    }

    private static func readOnce(executable: URL, codexHomeOverride: String?) throws -> AttemptResult {
        let server = Process()
        let input = Pipe()
        let output = Pipe()
        server.executableURL = executable
        server.arguments = ["app-server"]
        server.currentDirectoryURL = QuotaCLI.home
        server.standardInput = input
        server.standardOutput = output
        server.standardError = FileHandle.nullDevice
        var environment = ["HOME": QuotaCLI.home.path, "PATH": QuotaCLI.paths.joined(separator: ":"),
                           "CODEX_AUTH_MODE": "chatgpt"]
        for key in ["USER", "LOGNAME", "TMPDIR", "CODEX_HOME"] {
            environment[key] = ProcessInfo.processInfo.environment[key]
        }
        if let codexHomeOverride {
            environment["CODEX_HOME"] = codexHomeOverride
        }
        server.environment = environment

        let writer = input.fileHandleForWriting
        let reader = output.fileHandleForReading
        try server.run()
        QuotaCLI.registerProcess(server)
        try? input.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()
        defer {
            try? writer.close()
            try? reader.close()
            QuotaCLI.stopProcess(server)
            QuotaCLI.unregisterProcess(server)
        }

        let connection = RPCConnection(writer: writer, reader: reader)
        var reportedCodexHome: String?
        do {
            try connection.send(["id": 0, "method": "initialize", "params": [
                "clientInfo": ["name": "codex_quota_battery", "version": "1.0.0"]
            ]])
            let initialization = try connection.response(id: 0)
            guard let handshake = try JSONSerialization.jsonObject(with: initialization) as? [String: Any],
                  let initResult = handshake["result"] as? [String: Any] else {
                return AttemptResult(reading: nil, reportedCodexHome: nil)
            }
            reportedCodexHome = initResult["codexHome"] as? String
            try connection.send(["method": "initialized", "params": [String: String]()])
            try connection.send(["id": 1, "method": "account/rateLimits/read", "params": [String: String]()])

            let data = try connection.response(id: 1)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            let result = try decoder.decode(Response.self, from: data).result
            let codex = result?.rateLimitsByLimitId?["codex"]?.windows ?? []
            let windows = codex.isEmpty ? result?.rateLimits?.windows ?? [] : codex
            guard !windows.isEmpty else {
                return AttemptResult(reading: nil, reportedCodexHome: reportedCodexHome)
            }
            return AttemptResult(reading: QuotaReading(windows: windows), reportedCodexHome: reportedCodexHome)
        } catch {
            return AttemptResult(reading: nil, reportedCodexHome: reportedCodexHome)
        }
    }
}

struct QuotaSnapshot: Codable {
    private static let failureLimit = 3

    let quota: QuotaReading
    let checkedAt: Date
    private(set) var consecutiveFailures = 0
    let passive: Bool?

    init(quota: QuotaReading, checkedAt: Date, consecutiveFailures: Int = 0, passive: Bool? = nil) {
        self.quota = quota
        self.checkedAt = checkedAt
        self.consecutiveFailures = consecutiveFailures
        self.passive = passive
    }

    var displayableQuota: QuotaReading? {
        consecutiveFailures < Self.failureLimit ? quota : nil
    }

    mutating func recordFailure() -> Bool {
        guard consecutiveFailures < Self.failureLimit else { return false }
        consecutiveFailures += 1
        return true
    }
}

enum QuotaError: Error {
    case cliMissing
    case unavailable
}

private final class RPCConnection {
    private struct Message: Decodable { let id: Int? }

    private let writer: FileHandle
    private let reader: FileHandle
    private let deadline = ProcessInfo.processInfo.systemUptime + 15
    private let decoder = JSONDecoder()
    private var buffer = Data()
    private var chunk = [UInt8](repeating: 0, count: 16_384)

    init(writer: FileHandle, reader: FileHandle) {
        self.writer = writer
        self.reader = reader
    }

    func send(_ message: [String: Any]) throws {
        var data = try JSONSerialization.data(withJSONObject: message)
        data.append(0x0a)
        try writer.write(contentsOf: data)
    }

    func response(id: Int) throws -> Data {
        while ProcessInfo.processInfo.systemUptime < deadline {
            if let newline = buffer.firstIndex(of: 0x0a) {
                let line = Data(buffer.prefix(upTo: newline))
                buffer.removeSubrange(...newline)
                if let message = try? decoder.decode(Message.self, from: line), message.id == id {
                    return line
                }
                continue
            }

            var descriptor = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
            let timeout = max(0, deadline - ProcessInfo.processInfo.systemUptime)
            let ready = poll(&descriptor, 1, Int32((timeout * 1_000).rounded(.up)))
            if ready < 0 && errno == EINTR { continue }
            guard ready > 0 else { throw QuotaError.unavailable }
            // Read one available chunk. The server keeps stdout open between replies.
            let count = Darwin.read(reader.fileDescriptor, &chunk, chunk.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw QuotaError.unavailable }
            buffer.append(chunk, count: count)
            guard buffer.count <= 1_048_576 else { throw QuotaError.unavailable }
        }
        throw QuotaError.unavailable
    }
}
