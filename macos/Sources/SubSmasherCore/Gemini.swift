import Foundation
import os

/// What `agy usage --json` prints, which Antigravity documents. The models in each group share a 5-hour and a weekly
/// limit.
public struct GeminiReport: Decodable, Sendable {
    public struct Bucket: Decodable, Sendable {
        /// "5h" or "weekly".
        public let window: String?
        public let remainingFraction: Double?
        /// 1970-01-01T00:00:00Z while nothing has been used, as no reset is scheduled.
        public let resetTime: String?
    }

    public struct Group: Decodable, Sendable {
        public let name: String?
        public let buckets: [Bucket]?
    }

    public struct Command: Decodable, Sendable {
        public struct Result: Decodable, Sendable {
            public let groups: [Group]?
        }

        public let data: Result?
    }

    public let status: String?
    public let error: String?
    public let command: Command?
}

public enum GeminiClient {
    /// agy would use these instead of the Google sign-in, which is the one with plan usage.
    static let apiKeyVariables = [
        "GEMINI_API_KEY", "GOOGLE_API_KEY", "GOOGLE_GENERATIVE_AI_API_KEY", "GOOGLE_APPLICATION_CREDENTIALS",
    ]
    static let maxOutput = 1024 * 1024

    /// `agy` if it's a path, else that command on PATH or where the Antigravity CLI's installers put it. An app opened
    /// from Finder gets a minimal PATH, so the install locations matter there.
    static func find(agy: String) -> String? {
        if agy.contains("/") {
            let path = expandHome(agy)
            return FileManager.default.isExecutableFile(atPath: path) ? path : nil
        }
        let home = NSHomeDirectory()
        let dirs =
            (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
            + ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        return dirs.map { "\($0)/\(agy)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Runs `agy usage --json`, which reads the plan usage of the Google account agy is signed in to, without calling a
    /// model, and refreshes that sign-in itself. It runs in a private dir, with stdin closed and without the API keys
    /// agy would use instead. Once the sign-in has ended agy would open a browser to sign in again, so `open`,
    /// `xdg-open` and `$BROWSER` there are scripts that fail. Blocks while agy runs, for up to `timeout`, so call it
    /// off the main actor.
    public static func fetch(
        agy: String, timeout: TimeInterval = 60,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> GeminiReport {
        guard let path = find(agy: agy) else {
            throw UsageError("agy not found: \(agy) (install the Antigravity CLI, or set agy to its path)")
        }
        let files = FileManager.default
        let dir = files.temporaryDirectory.appending(path: "subsmash-agy-\(UUID().uuidString)")
        try files.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: dir) }
        for command in ["open", "xdg-open"] {
            guard
                files.createFile(
                    atPath: dir.appending(path: command).path, contents: Data("#!/bin/sh\nexit 1\n".utf8),
                    attributes: [.posixPermissions: 0o700])
            else { throw UsageError("could not write to \(dir.path)") }
        }
        var environment = environment
        for key in apiKeyVariables { environment[key] = nil }
        environment["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
        environment["BROWSER"] = dir.appending(path: "open").path
        environment["PATH"] = [dir.path, environment["PATH"]].compactMap { $0 }.joined(separator: ":")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["usage", "--json"]
        process.currentDirectoryURL = dir
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let pipes = [Pipe(), Pipe()]
        process.standardOutput = pipes[0]
        process.standardError = pipes[1]
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()

        // Both are read as agy prints, so it never waits on a full pipe, and kept up to maxOutput.
        let output = OSAllocatedUnfairLock(initialState: [Data(), Data()])
        let reads = DispatchGroup()
        for (index, pipe) in pipes.enumerated() {
            let handle = pipe.fileHandleForReading
            DispatchQueue.global().async(group: reads) {
                while let chunk = try? handle.read(upToCount: 65536), !chunk.isEmpty {
                    output.withLock { if $0[index].count <= maxOutput { $0[index].append(chunk) } }
                }
            }
        }
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            throw UsageError("agy usage timed out after \(String(format: "%g", timeout))s")
        }
        _ = reads.wait(timeout: .now() + 5)
        let (stdout, stderr) = output.withLock { ($0[0], $0[1]) }
        if stdout.count + stderr.count > maxOutput { throw UsageError("agy usage printed too much output") }
        return try report(stdout: stdout, stderr: stderr, status: process.terminationStatus)
    }

    /// The report, or why there isn't one, from what agy printed and its exit status.
    static func report(stdout: Data, stderr: Data, status: Int32) throws -> GeminiReport {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let report = try? decoder.decode(GeminiReport.self, from: stdout)
        if let report, report.status == "SUCCESS" { return report }
        let error = report?.error?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let errors = String(decoding: stderr, as: UTF8.self)
        let signedOut =
            /not (logged|signed) in|unauthenticated|authentication required|login required|please (log|sign) in/
            .ignoresCase()
        if "\(error)\n\(errors)".contains(signedOut) {
            throw UsageError("agy is signed out (run: agy acp --login)")
        }
        let lastLine = errors.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").last
        let detail =
            (error.isEmpty ? nil : error) ?? lastLine.map { String($0.prefix(200)) }
            ?? report?.status.map { "status \($0)" } ?? (status != 0 ? "exit code \(status)" : nil)
        guard let detail else { throw UsageError("unexpected agy usage output") }
        throw UsageError("agy usage failed: \(detail)")
    }
}
