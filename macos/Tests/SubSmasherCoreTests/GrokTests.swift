import Foundation
import Testing

@testable import SubSmasherCore

struct GrokTests {
    // Trimmed from a real GetSandUsageStatus response.
    static let response = """
        {
          "currentPeriodStart": "2026-10-30T14:24:32.444Z",
          "nextResetTimestampUtc": "2026-11-06T14:24:32.444Z",
          "usagePercent": 31.892770105605198,
          "hasAvailableUsage": true,
          "hasNonZeroIncludedLimit": true,
          "onDemandSettings": {"visible": true, "eligible": true},
          "grokPlanLabel": "Grok Bot Plan",
          "cursorPlanName": "Ultra",
          "isUnified": true,
          "billingBrand": "SAND_BILLING_BRAND_GROK"
        }
        """

    static func decode(_ json: String) throws -> GrokUsage {
        try JSONDecoder().decode(GrokUsage.self, from: Data(json.utf8))
    }

    @Test func profileUsageFromGrokResponse() throws {
        let profile = ProfileUsage(grok: try Self.decode(Self.response), bankedResets: [])
        #expect(profile.subscriptionType == "Ultra")
        #expect(profile.rows == [
            UsageRow(label: "Weekly", percent: 31.892770105605198, resetsAt: UsageTests.date("2026-11-06T14:24:32.444Z"))
        ])
        #expect(profile.resets == nil)
    }

    @Test func bankedResetsCountFromStringAndSoonestExpiry() throws {
        let usage = try Self.decode(#"{"usagePercent": 100, "availableBankedResetCount": "2", "grokPlanLabel": "SuperGrok"}"#)
        let resets = try JSONDecoder().decode(
            [GrokBankedReset].self,
            from: Data(#"[{"expiresAt": "2026-11-20T00:00:00Z"}, {"expiresAt": "2026-11-01T15:30:00Z"}]"#.utf8))
        let profile = ProfileUsage(grok: usage, bankedResets: resets)
        #expect(profile.subscriptionType == "SuperGrok")
        #expect(profile.rows == [UsageRow(label: "Weekly", percent: 100, resetsAt: nil)])
        #expect(profile.resets == ResetsSummary(available: 2, nextExpiry: UsageTests.date("2026-11-01T15:30:00Z")))
    }

    @Test func pooledEnterpriseAllowanceHasNoRows() throws {
        let usage = try Self.decode(#"{"usagePercent": 5, "usesPooledEnterpriseAllowance": true}"#)
        #expect(ProfileUsage(grok: usage, bankedResets: []).rows.isEmpty)
    }

    @Test func decryptsElectronSafeStorage() throws {
        // Encrypted with node:crypto the way Electron does on macOS, using password "test-password".
        let stored = "cursor-safe-storage:v1:djEwaTKn8QSpJ4aIH7pIsFHxMWdeVpGH4Q7X7hMfDsr+cpE="
        #expect(try GrokAuth.decrypt(stored, password: "test-password") == "header.payload.signature")
        #expect(throws: UsageError("could not decrypt Cursor's saved login")) {
            try GrokAuth.decrypt(stored, password: "wrong")
        }
    }

    @Test func readsCursorsSavedToken() throws {
        let token = CodexTests.jwt(exp: Date.now.addingTimeInterval(3600).timeIntervalSince1970)
        let dir = try Self.cursorDir(token: token)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(try GrokAuth.resolve(cursorDir: dir.path + "/") == token)
    }

    @Test func rejectsExpiredToken() throws {
        let dir = try Self.cursorDir(token: CodexTests.jwt(exp: Date.now.timeIntervalSince1970 - 60))
        defer { try? FileManager.default.removeItem(at: dir) }
        let error = #expect(throws: UsageError.self) { try GrokAuth.resolve(cursorDir: dir.path) }
        #expect(error?.message.hasPrefix("access token expired") == true)
    }

    @Test func readsWALModeDatabaseWhileCursorIsClosed() throws {
        let token = CodexTests.jwt(exp: Date.now.addingTimeInterval(3600).timeIntervalSince1970)
        let dir = try Self.cursorDir(token: token, wal: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(!FileManager.default.fileExists(atPath: dir.path + "/User/globalStorage/state.vscdb-wal"))
        #expect(try GrokAuth.resolve(cursorDir: dir.path) == token)
    }

    @Test func reportsSignedOutCursor() throws {
        let dir = try Self.cursorDir(token: nil)
        defer { try? FileManager.default.removeItem(at: dir) }
        let error = #expect(throws: UsageError.self) { try GrokAuth.resolve(cursorDir: dir.path) }
        #expect(error?.message.hasPrefix("no Cursor login found in") == true)
    }

    @Test func reportsDirWithNoCursorData() {
        #expect(throws: UsageError("no Cursor data found in /nonexistent/Cursor")) {
            try GrokAuth.resolve(cursorDir: "/nonexistent/Cursor")
        }
    }

    /// Encrypted like the token in `decryptsElectronSafeStorage`, without Cursor's prefix, as Grok Bot stores it.
    static let grokBotToken = "djEwaTKn8QSpJ4aIH7pIsFHxMWdeVpGH4Q7X7hMfDsr+cpE="
    /// "eyJhbGciOiJub25lIn0.eyJleHAiOjF9.sig", a token that expired in 1970, encrypted the same way.
    static let expiredGrokBotToken = "djEwWYhmSnp1q+qiTrBMIfHTGvYEQj2TaoQN7q2MC1MmzFnsG2eHunAwG+QtPfDuxWan"

    @Test func readsGrokBotsActiveAccount() throws {
        let dir = try Self.grokBotDir(active: Self.grokBotToken, other: Self.expiredGrokBotToken)
        defer { try? FileManager.default.removeItem(at: dir) }
        let token = try GrokAuth.resolve(grokBotDir: dir.path + "/", readKey: { "test-password" })
        #expect(token == "header.payload.signature")
    }

    @Test func rejectsExpiredGrokBotToken() throws {
        let dir = try Self.grokBotDir(active: Self.expiredGrokBotToken, other: Self.grokBotToken)
        defer { try? FileManager.default.removeItem(at: dir) }
        let error = #expect(throws: UsageError.self) {
            try GrokAuth.resolve(grokBotDir: dir.path, readKey: { "test-password" })
        }
        #expect(error?.message.hasSuffix("(open Grok Bot to refresh it)") == true)
    }

    @Test func reportsGrokBotKeyThatDoesNotDecrypt() throws {
        let dir = try Self.grokBotDir(active: Self.grokBotToken, other: Self.grokBotToken)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(throws: UsageError("could not decrypt Grok Bot's saved login")) {
            try GrokAuth.resolve(grokBotDir: dir.path, readKey: { "wrong" })
        }
    }

    @Test func reportsSignedOutGrokBot() throws {
        let dir = try Self.grokBotDir(active: nil, other: nil)
        defer { try? FileManager.default.removeItem(at: dir) }
        let error = #expect(throws: UsageError.self) {
            try GrokAuth.resolve(grokBotDir: dir.path, readKey: { "test-password" })
        }
        #expect(error?.message.hasPrefix("no Grok Bot login found in") == true)
    }

    @Test func reportsDirWithNoGrokBotData() {
        #expect(throws: UsageError("no Grok Bot data found in /nonexistent/Grok Bot")) {
            try GrokAuth.resolve(grokBotDir: "/nonexistent/Grok Bot", readKey: { "test-password" })
        }
    }

    @Test func cursorErrorMessage() {
        #expect(UsageClient.errorMessage(Data(#"{"code":"unauthenticated","message":"Not logged in"}"#.utf8))
            == "Not logged in")
    }

    /// A Cursor data dir whose state.vscdb holds `token` unencrypted, as Cursor stores it without an OS keychain. With
    /// `wal`, the database is in WAL mode, as Cursor keeps it, and closed, as it is while Cursor isn't running.
    static func cursorDir(token: String?, wal: Bool = false) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "subsmash-test-\(UUID().uuidString)")
        let storage = dir.appending(path: "User/globalStorage")
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        var sql = wal ? "PRAGMA journal_mode = WAL;" : ""
        sql += "CREATE TABLE ItemTable (key TEXT UNIQUE ON CONFLICT REPLACE, value BLOB);"
        if let token { sql += "INSERT INTO ItemTable VALUES ('cursorAuth/accessToken', '\(token)');" }
        if wal { sql += "PRAGMA wal_checkpoint(TRUNCATE);" }
        let database = storage.appending(path: "state.vscdb").path
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = [database, sql]
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        // Cursor's SQLite deletes these when it closes the database, but macOS's keeps them.
        for suffix in ["-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: database + suffix)
        }
        return dir
    }

    /// A Grok Bot data dir signed in to two accounts, with these encrypted access tokens. Nil for both is signed out.
    static func grokBotDir(active: String?, other: String?) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "subsmash-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var secrets: [String: Any] = ["version": 1]
        if let active, let other {
            let accounts: [String: Any] = [
                "active": "a",
                "accounts": ["a": ["cursor-access-token": active], "b": ["cursor-access-token": other]],
            ]
            let json = try JSONSerialization.data(withJSONObject: accounts)
            secrets["cursor-accounts"] = String(decoding: json, as: UTF8.self)
        }
        try JSONSerialization.data(withJSONObject: secrets).write(to: dir.appending(path: "sand-secrets.json"))
        return dir
    }
}
