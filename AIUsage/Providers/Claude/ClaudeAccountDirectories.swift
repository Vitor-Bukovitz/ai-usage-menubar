import Foundation

/// Which Claude Code config folder holds the personal account and which the
/// work account. Each folder's `.claude.json` records the signed-in account's
/// `organizationType`; Team and Enterprise organizations count as work.
struct ClaudeAccountDirectories: Equatable, Sendable {
    static let defaultDirectory = "~/.claude"
    static let legacyWorkDirectory = "~/.claude-work"
    static let current = discover()

    /// Config folders, written with `~`. `defaultDirectory` means Claude
    /// Code's own default location.
    let personal: String
    let work: String?

    static func discover(home: String = NSHomeDirectory()) -> Self {
        let siblings = (try? FileManager.default.contentsOfDirectory(atPath: home)) ?? []
        let candidates = [defaultDirectory] + siblings
            .filter { $0.hasPrefix(".claude-") }
            .sorted()
            .map { "~/\($0)" }
        let accounts = candidates.compactMap { directory in
            organizationType(of: directory, home: home).map { (directory, $0) }
        }
        let work = accounts.first { workTypes.contains($0.1) }?.0
        let personal = accounts.first { $0.0 != work }?.0 ?? defaultDirectory
        let legacyWork = FileManager.default.fileExists(
            atPath: home + legacyWorkDirectory.dropFirst()
        ) ? legacyWorkDirectory : nil
        return Self(personal: personal, work: work ?? legacyWork)
    }

    /// The personal folder to hand `ClaudeAuthStore`: nil keeps following
    /// `CLAUDE_CONFIG_DIR` for people with a single account. The work account
    /// is always pinned to its folder, so that variable can't redirect it.
    static func authDirectory(_ directory: String) -> String? {
        directory == defaultDirectory ? nil : directory
    }

    private static let workTypes: Set<String> = ["claude_team", "claude_enterprise"]

    private struct Config: Decodable {
        struct Account: Decodable { let organizationType: String? }
        let oauthAccount: Account?
    }

    private static func organizationType(of directory: String, home: String) -> String? {
        // Claude Code keeps the default folder's account file beside it, in
        // `~/.claude.json`, and a custom folder's inside it.
        let relative = directory == defaultDirectory
            ? "/.claude.json"
            : "\(directory.dropFirst())/.claude.json"
        guard let data = FileManager.default.contents(atPath: home + relative),
              let config = try? JSONDecoder().decode(Config.self, from: data),
              let account = config.oauthAccount else {
            return nil
        }
        return account.organizationType ?? ""
    }
}
