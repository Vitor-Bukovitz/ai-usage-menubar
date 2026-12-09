import XCTest
@testable import AIUsage

final class ClaudeAccountDirectoriesTests: XCTestCase {
    func testTeamAccountInDefaultFolderIsWork() throws {
        let home = try makeHome([
            "/.claude.json": "claude_team",
            "/.claude-personal/.claude.json": "claude_max"
        ])
        XCTAssertEqual(
            ClaudeAccountDirectories.discover(home: home),
            ClaudeAccountDirectories(personal: "~/.claude-personal", work: "~/.claude")
        )
        XCTAssertNil(ClaudeAccountDirectories.authDirectory("~/.claude"))
    }

    func testPersonalDefaultWithWorkFolder() throws {
        let home = try makeHome([
            "/.claude.json": "claude_pro",
            "/.claude-work/.claude.json": "claude_enterprise"
        ])
        XCTAssertEqual(
            ClaudeAccountDirectories.discover(home: home),
            ClaudeAccountDirectories(personal: "~/.claude", work: "~/.claude-work")
        )
    }

    func testSinglePersonalAccountHasNoWork() throws {
        let home = try makeHome(["/.claude.json": "claude_max"])
        XCTAssertEqual(
            ClaudeAccountDirectories.discover(home: home),
            ClaudeAccountDirectories(personal: "~/.claude", work: nil)
        )
    }

    func testPinnedDefaultFolderIgnoresConfigDirOverride() {
        let oauth = ClaudeOAuth(
            accessToken: "work",
            refreshToken: nil,
            expiresAt: nil,
            subscriptionType: nil,
            rateLimitTier: nil,
            scopes: nil
        )
        let keychain = MemoryKeychain(currentUser: [
            "Claude Code-credentials": encodedJSON(ClaudeCredentialsDocument(claudeAiOauth: oauth))
        ])
        let store = ClaudeAuthStore(
            environment: MockEnvironment(values: ["CLAUDE_CONFIG_DIR": "/tmp/personal"]),
            files: MemoryFiles([:]),
            keychain: keychain,
            configDirectory: "~/.claude"
        )

        XCTAssertEqual(store.loadCandidates().map(\.oauth.accessToken), ["work"])
    }

    private func makeHome(_ accounts: [String: String]) throws -> String {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).path
        addTeardownBlock { try? FileManager.default.removeItem(atPath: home) }
        for (path, type) in accounts {
            let url = URL(fileURLWithPath: home + path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data(#"{"oauthAccount":{"organizationType":"\#(type)"}}"#.utf8)
                .write(to: url)
        }
        return home
    }
}
