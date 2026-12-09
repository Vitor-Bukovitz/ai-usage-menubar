import XCTest
@testable import AIUsage

@MainActor
final class MenuBarBadgeTests: XCTestCase {
    func testBadgesAppearOnlyWhenBothClaudeAccountsAreShown() async {
        let store = UsageStore(
            providers: [ProviderID.claude, .claudeWork, .codex].map(provider),
            availabilityChecker: FixedProviderAvailabilityChecker(
                installed: [.claude, .claudeWork, .codex]
            )
        )
        await store.refresh()

        let personalOnly = store.menuBarProviderReadings(
            for: configurations([.claude, .codex])
        )
        XCTAssertEqual(personalOnly.map(\.badge), [nil, nil])

        let both = store.menuBarProviderReadings(
            for: configurations([.claude, .claudeWork, .codex])
        )
        XCTAssertEqual(both.map(\.badge), ["P", "W", nil])
    }

    private func provider(_ id: ProviderID) -> SequencedProvider {
        SequencedProvider(
            id: id,
            results: [.success(ProviderSnapshot(
                provider: id,
                planName: nil,
                windows: [QuotaWindow(kind: .weekly, usedPercent: 10, resetsAt: nil)],
                fetchedAt: Date()
            ))]
        )
    }

    private func configurations(
        _ ids: [ProviderID]
    ) -> [MenuBarProviderConfiguration] {
        ids.map { MenuBarProviderConfiguration(provider: $0, metrics: [.weekly]) }
    }
}
