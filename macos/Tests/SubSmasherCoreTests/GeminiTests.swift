import Foundation
import Testing

@testable import SubSmasherCore

struct GeminiTests {
    // Trimmed from a real `agy usage --json` report.
    static let report = """
        {
          "conversation_id": "",
          "status": "SUCCESS",
          "command": {
            "name": "usage",
            "data": {
              "groups": [
                {
                  "name": "Gemini Models",
                  "buckets": [
                    {"id": "gemini-weekly", "name": "Weekly Limit Remaining", "window": "weekly",
                     "remaining_fraction": 0.989983320236206, "reset_time": "2026-12-15T08:20:16Z"},
                    {"id": "gemini-5h", "name": "Five Hour Limit Remaining", "window": "5h",
                     "remaining_fraction": 0.9899333119392395, "reset_time": "2026-12-08T13:20:16Z"}
                  ]
                },
                {
                  "name": "Claude and GPT models",
                  "buckets": [
                    {"id": "3p-weekly", "name": "Weekly Limit Remaining", "window": "weekly",
                     "remaining_fraction": 1, "reset_time": "1970-01-01T00:00:00Z"},
                    {"id": "3p-5h", "name": "Five Hour Limit Remaining", "window": "5h",
                     "remaining_fraction": 1, "reset_time": "1970-01-01T00:00:00Z"}
                  ]
                }
              ]
            }
          }
        }
        """

    static func decode(_ json: String) throws -> GeminiReport {
        try GeminiClient.report(stdout: Data(json.utf8), stderr: Data(), status: 0)
    }

    @Test func profileUsageFromAgyReportLeavesOutUnusedGroup() throws {
        let profile = ProfileUsage(gemini: try Self.decode(Self.report))
        #expect(profile.subscriptionType == nil)
        #expect(profile.rows == [
            UsageRow(
                label: "Session (5h)", percent: (1 - 0.9899333119392395) * 100,
                resetsAt: UsageTests.date("2026-12-08T13:20:16Z")),
            UsageRow(
                label: "Weekly", percent: (1 - 0.989983320236206) * 100,
                resetsAt: UsageTests.date("2026-12-15T08:20:16Z")),
        ])
        #expect(profile.weeklyPercent == (1 - 0.989983320236206) * 100)
    }

    @Test func unusedGeminiLimitsShowAsZeroAndAnotherGroupOnceUsed() throws {
        let unused = #""remaining_fraction": 1, "reset_time": "1970-01-01T00:00:00Z""#
        let report = try Self.decode(
            """
            {"status": "SUCCESS", "command": {"data": {"groups": [
              {"name": "Gemini Models", "buckets": [
                {"window": "5h", \(unused)}, {"window": "weekly", \(unused)}
              ]},
              {"name": "Claude and GPT models", "buckets": [
                {"window": "5h", \(unused)},
                {"window": "weekly", "remaining_fraction": 0.25, "reset_time": "2026-12-10T08:23:00Z"}
              ]}
            ]}}}
            """)
        #expect(ProfileUsage(gemini: report).rows == [
            UsageRow(label: "Session (5h)", percent: 0, resetsAt: nil),
            UsageRow(label: "Weekly", percent: 0, resetsAt: nil),
            UsageRow(label: "Session (5h) Claude and GPT", percent: 0, resetsAt: nil),
            UsageRow(label: "Weekly Claude and GPT", percent: 75, resetsAt: UsageTests.date("2026-12-10T08:23:00Z")),
        ])
    }

    @Test func fetchReturnsTheReportAgyPrints() throws {
        let agy = try Self.agy("[ \"$*\" = \"usage --json\" ] && cat <<'EOF'\n\(Self.report)\nEOF")
        defer { try? FileManager.default.removeItem(at: agy.deletingLastPathComponent()) }
        let report = try GeminiClient.fetch(agy: agy.path)
        #expect(report.status == "SUCCESS")
        #expect(report.command?.data?.groups?.map(\.name) == ["Gemini Models", "Claude and GPT models"])
    }

    @Test func runsAgyWithoutAPIKeysAndUnableToOpenABrowser() throws {
        var environment = ProcessInfo.processInfo.environment
        for key in ["GEMINI_API_KEY", "GOOGLE_API_KEY", "GOOGLE_GENERATIVE_AI_API_KEY"] { environment[key] = "key" }
        environment["GOOGLE_APPLICATION_CREDENTIALS"] = "/key.json"
        environment["AGY_CLI_DISABLE_AUTO_UPDATE"] = "false"
        // Each launcher is only run if it's in the private dir agy runs in.
        let agy = try Self.agy(
            """
            for name in GEMINI_API_KEY GOOGLE_API_KEY GOOGLE_GENERATIVE_AI_API_KEY GOOGLE_APPLICATION_CREDENTIALS \\
              AGY_CLI_DISABLE_AUTO_UPDATE; do
              result="$result $(printenv "$name" || echo unset)"
            done
            for launcher in open xdg-open "$BROWSER"; do
              path=$(command -v "$launcher")
              if [ -n "$path" ] && [ "$(dirname "$path")" -ef . ] && ! "$path" https://example.com; then
                result="$result blocked"
              else
                result="$result open"
              fi
            done
            printf '{"status": "ERROR", "error": "%s"}' "$result"
            """)
        defer { try? FileManager.default.removeItem(at: agy.deletingLastPathComponent()) }
        #expect(throws: UsageError("agy usage failed: unset unset unset unset true blocked blocked blocked")) {
            try GeminiClient.fetch(agy: agy.path, environment: environment)
        }
    }

    @Test func reportsSignedOutAgy() throws {
        let agy = try Self.agy("echo 'not signed in; run `agy` to sign in first' >&2; exit 1")
        defer { try? FileManager.default.removeItem(at: agy.deletingLastPathComponent()) }
        #expect(throws: UsageError("agy is signed out (run: agy acp --login)")) {
            try GeminiClient.fetch(agy: agy.path)
        }
    }

    @Test func reportsReportThatIsNotASuccess() throws {
        let agy = try Self.agy(#"echo '{"status": "ERROR", "error": "quota service unavailable"}'; exit 1"#)
        defer { try? FileManager.default.removeItem(at: agy.deletingLastPathComponent()) }
        #expect(throws: UsageError("agy usage failed: quota service unavailable")) {
            try GeminiClient.fetch(agy: agy.path)
        }
    }

    @Test func reportsAgyFailingWithoutAReport() throws {
        let agy = try Self.agy("echo 'starting'; echo 'boom' >&2; exit 2")
        defer { try? FileManager.default.removeItem(at: agy.deletingLastPathComponent()) }
        #expect(throws: UsageError("agy usage failed: boom")) { try GeminiClient.fetch(agy: agy.path) }
    }

    @Test func killsAgyAndWhatItStartedWhenItTakesTooLong() throws {
        let agy = try Self.agy(#"[ "$1" = usage ] || exit 0; trap '' TERM; sleep 10 & echo $! > "$0.child"; wait"#)
        defer { try? FileManager.default.removeItem(at: agy.deletingLastPathComponent()) }
        try Process.run(agy, arguments: []).waitUntilExit()
        #expect(throws: UsageError("agy usage timed out after 0.5s")) {
            try GeminiClient.fetch(agy: agy.path, timeout: 0.5)
        }
        let written = try String(contentsOf: agy.appendingPathExtension("child"), encoding: .utf8)
        let child = try #require(Int32(written.trimmingCharacters(in: .whitespacesAndNewlines)))
        let deadline = Date.now + 2
        while kill(child, 0) == 0, Date.now < deadline { usleep(10_000) }
        #expect(kill(child, 0) == -1)
    }

    @Test func reportsAgyMissing() {
        #expect(
            throws: UsageError("agy not found: /nonexistent/agy (install the Antigravity CLI, or set agy to its path)")
        ) {
            try GeminiClient.fetch(agy: "/nonexistent/agy")
        }
    }

    @Test func reportsOutputThatIsNotAReport() {
        #expect(throws: UsageError("unexpected agy usage output")) {
            try GeminiClient.report(stdout: Data(), stderr: Data(), status: 0)
        }
        #expect(throws: UsageError("agy usage failed: status ERROR")) {
            try GeminiClient.report(stdout: Data(#"{"status": "ERROR"}"#.utf8), stderr: Data(), status: 1)
        }
    }

    /// An agy that runs `script` with sh, alone in a temp dir.
    static func agy(_ script: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "subsmash-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let agy = dir.appending(path: "agy")
        try Data("#!/bin/sh\n\(script)\n".utf8).write(to: agy)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: agy.path)
        return agy
    }
}
