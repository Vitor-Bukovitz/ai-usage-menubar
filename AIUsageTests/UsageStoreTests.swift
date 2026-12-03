import XCTest
@testable import AIUsage

@MainActor
final class UsageStoreTests: XCTestCase {
    func testTransientFailureRetainsLastGoodAndMarksMetricStale() async {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = ProviderSnapshot(
            provider: .claude,
            planName: "Pro",
            windows: [QuotaWindow(kind: .session, usedPercent: 72, resetsAt: nil)],
            fetchedAt: now
        )
        let claude = SequencedProvider(
            id: .claude,
            results: [
                .success(snapshot),
                .failure(ProviderFailure(.transient, "Offline"))
            ]
        )
        let store = UsageStore(
            providers: [claude],
            availabilityChecker: FixedProviderAvailabilityChecker(
                installed: [.claude]
            )
        )
        let item = MenuBarItemID(provider: .claude, metric: .session)

        await store.refresh()
        await store.refresh()

        XCTAssertEqual(store.states[.claude]?.snapshot, snapshot)
        XCTAssertTrue(store.states[.claude]?.isStale == true)
        XCTAssertEqual(
            store.menuBarReading(for: item),
            MenuBarReading(
                provider: .claude,
                metric: .session,
                value: .percentage(72),
                displayMode: .used,
                isStale: true
            )
        )
    }

    func testMenuBarReadingCarriesRiskFromSnapshot() async {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func store(used: Double) -> UsageStore {
            let snapshot = ProviderSnapshot(
                provider: .claude,
                planName: "Pro",
                windows: [QuotaWindow(
                    kind: .session,
                    usedPercent: used,
                    resetsAt: t0.addingTimeInterval(5 * 3_600),
                    startsAt: t0
                )],
                fetchedAt: t0.addingTimeInterval(3_600)
            )
            return UsageStore(
                providers: [SequencedProvider(id: .claude, results: [.success(snapshot)])],
                availabilityChecker: FixedProviderAvailabilityChecker(installed: [.claude])
            )
        }
        let item = MenuBarItemID(provider: .claude, metric: .session)

        let fast = store(used: 40)
        await fast.refresh()
        XCTAssertEqual(fast.menuBarReading(for: item)?.isAtRisk, true)

        let slow = store(used: 10)
        await slow.refresh()
        XCTAssertEqual(slow.menuBarReading(for: item)?.isAtRisk, false)
    }

    func testAuthenticationFailureClearsLastGoodAndHidesUnavailableMetric() async {
        let snapshot = ProviderSnapshot(
            provider: .codex,
            planName: nil,
            windows: [QuotaWindow(kind: .session, usedPercent: 18, resetsAt: nil)],
            fetchedAt: Date()
        )
        let codex = SequencedProvider(
            id: .codex,
            results: [
                .success(snapshot),
                .failure(ProviderFailure(.authentication, "Logged out"))
            ]
        )
        let store = UsageStore(
            providers: [codex],
            availabilityChecker: FixedProviderAvailabilityChecker(
                installed: [.codex]
            )
        )
        let item = MenuBarItemID(provider: .codex, metric: .session)

        await store.refresh()
        await store.refresh()

        XCTAssertNil(store.states[.codex]?.snapshot)
        XCTAssertNil(store.menuBarReading(for: item))
        XCTAssertEqual(store.availableMenuBarItems(for: .codex), [])
    }

    func testMenuBarReadingsUseExactMetricsInUserOrder() async {
        let claude = SequencedProvider(
            id: .claude,
            results: [.success(snapshot(
                provider: .claude,
                session: 20,
                weekly: 35
            ))]
        )
        let codex = SequencedProvider(
            id: .codex,
            results: [.success(snapshot(
                provider: .codex,
                session: 81,
                weekly: 42
            ))]
        )
        let store = UsageStore(
            providers: [claude, codex],
            availabilityChecker: FixedProviderAvailabilityChecker()
        )
        let items = [
            MenuBarItemID(provider: .codex, metric: .weekly),
            MenuBarItemID(provider: .claude, metric: .session),
            MenuBarItemID(provider: .claude, metric: .weekly)
        ]

        await store.refresh()

        let readings = store.menuBarReadings(for: items)
        XCTAssertEqual(readings.map(\.provider), [.codex, .claude, .claude])
        XCTAssertEqual(readings.map(\.metric), [.weekly, .session, .weekly])
        XCTAssertEqual(
            readings.map(\.value),
            [.percentage(42), .percentage(20), .percentage(35)]
        )

        let groups = store.menuBarProviderReadings(
            for: [
                MenuBarProviderConfiguration(
                    provider: .codex,
                    metrics: [.weekly]
                ),
                MenuBarProviderConfiguration(
                    provider: .claude,
                    metrics: [.session, .weekly]
                )
            ]
        )
        XCTAssertEqual(groups.map(\.provider), [.codex, .claude])
        XCTAssertEqual(groups[0].readings.map(\.metric), [.weekly])
        XCTAssertEqual(
            groups[1].readings.map(\.metric),
            [.session, .weekly]
        )
    }

    func testProviderGroupFallsBackToDefaultMetricWhenSelectionIsMissing() async {
        // Some Claude accounts have no five-hour window: the API returns
        // `five_hour: null`, so a saved "session" selection yields nothing.
        let claude = SequencedProvider(
            id: .claude,
            results: [.success(ProviderSnapshot(
                provider: .claude,
                planName: "Max",
                windows: [
                    QuotaWindow(kind: .weekly, usedPercent: 1, resetsAt: nil),
                    QuotaWindow(kind: .fable, usedPercent: 0, resetsAt: nil)
                ],
                fetchedAt: Date()
            ))]
        )
        let store = UsageStore(
            providers: [claude],
            availabilityChecker: FixedProviderAvailabilityChecker(
                installed: [.claude]
            )
        )

        await store.refresh()

        let groups = store.menuBarProviderReadings(
            for: [MenuBarProviderConfiguration(
                provider: .claude,
                metrics: [.session]
            )]
        )
        XCTAssertEqual(groups.map(\.provider), [.claude])
        XCTAssertEqual(groups[0].readings.map(\.metric), [.weekly])
        XCTAssertEqual(groups[0].readings.map(\.value), [.percentage(1)])
    }

    func testExplicitWeeklyMetricNeverFallsBackToSession() async {
        let codex = SequencedProvider(
            id: .codex,
            results: [.success(ProviderSnapshot(
                provider: .codex,
                planName: "Pro",
                windows: [
                    QuotaWindow(
                        kind: .session,
                        usedPercent: 17,
                        resetsAt: nil
                    )
                ],
                fetchedAt: Date()
            ))]
        )
        let store = UsageStore(
            providers: [codex],
            availabilityChecker: FixedProviderAvailabilityChecker(
                installed: [.codex]
            )
        )
        let weekly = MenuBarItemID(provider: .codex, metric: .weekly)

        await store.refresh()

        XCTAssertNil(store.menuBarReading(for: weekly))
        XCTAssertFalse(store.isMenuBarItemAvailable(weekly))
    }

    func testAvailableMetricsComeOnlyFromTheLiveSnapshot() async {
        let snapshot = ProviderSnapshot(
            provider: .codex,
            planName: "Pro",
            windows: [
                QuotaWindow(
                    kind: .weekly,
                    usedPercent: 37,
                    resetsAt: nil
                ),
                QuotaWindow(
                    kind: .sparkSession,
                    usedPercent: 14,
                    resetsAt: nil
                ),
                QuotaWindow(
                    kind: .sparkWeekly,
                    usedPercent: 48,
                    resetsAt: nil
                )
            ],
            billingUsage: .flexCreditBalance(
                remainingCredits: 120,
                usdValue: 4.8
            ),
            fetchedAt: Date()
        )
        let store = UsageStore(
            providers: [
                SequencedProvider(id: .codex, results: [.success(snapshot)])
            ],
            availabilityChecker: FixedProviderAvailabilityChecker(
                installed: [.codex]
            )
        )

        await store.refresh()

        XCTAssertEqual(
            store.availableMenuBarItems(for: .codex),
            [
                MenuBarItemID(provider: .codex, metric: .weekly),
                MenuBarItemID(provider: .codex, metric: .spark),
                MenuBarItemID(provider: .codex, metric: .sparkWeekly),
                MenuBarItemID(provider: .codex, metric: .credits)
            ]
        )
        XCTAssertFalse(store.isMenuBarItemAvailable(
            MenuBarItemID(provider: .codex, metric: .session)
        ))
        XCTAssertEqual(
            store.menuBarReading(
                for: MenuBarItemID(provider: .codex, metric: .credits)
            )?.value,
            .credits(remaining: 120, usdValue: 4.8)
        )
    }

    func testMissingToolIsNeitherFetchedNorShown() async {
        let claude = CountingProvider(
            id: .claude,
            result: .success(snapshot(
                provider: .claude,
                session: 20,
                weekly: 35
            ))
        )
        let codex = CountingProvider(
            id: .codex,
            result: .success(snapshot(
                provider: .codex,
                session: 81,
                weekly: 42
            ))
        )
        let store = UsageStore(
            providers: [claude, codex],
            availabilityChecker: FixedProviderAvailabilityChecker(
                installed: [.claude]
            )
        )

        await store.refresh()
        let claudeFetches = await claude.fetchCallCount()
        let codexFetches = await codex.fetchCallCount()

        XCTAssertEqual(claudeFetches, 1)
        XCTAssertEqual(codexFetches, 0)
        XCTAssertTrue(store.isProviderVisibleInDashboard(.claude))
        XCTAssertFalse(store.isProviderVisibleInDashboard(.codex))
        XCTAssertEqual(
            store.menuBarReadings(for: [
                MenuBarItemID(provider: .claude, metric: .session),
                MenuBarItemID(provider: .codex, metric: .session)
            ]).map(\.provider),
            [.claude]
        )
        XCTAssertEqual(
            store.menuBarProviderReadings(
                for: [
                    MenuBarProviderConfiguration(
                        provider: .claude,
                        metrics: [.session]
                    ),
                    MenuBarProviderConfiguration(
                        provider: .codex,
                        metrics: [.session]
                    )
                ]
            ).map(\.provider),
            [.claude]
        )
    }

    func testWeeklyDefaultsRenderOnlyInstalledProviders() async {
        let installCombinations: [Set<ProviderID>] = [
            [],
            [.claude],
            [.codex],
            [.claude, .codex]
        ]

        for installedProviders in installCombinations {
            let claude = CountingProvider(
                id: .claude,
                result: .success(snapshot(
                    provider: .claude,
                    session: 20,
                    weekly: 35
                ))
            )
            let codex = CountingProvider(
                id: .codex,
                result: .success(snapshot(
                    provider: .codex,
                    session: 81,
                    weekly: 42
                ))
            )
            let store = UsageStore(
                providers: [claude, codex],
                availabilityChecker: FixedProviderAvailabilityChecker(
                    installed: installedProviders
                )
            )

            await store.refresh()

            let suiteName =
                "UsageStoreTests.installation.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suiteName)!
            defaults.removePersistentDomain(forName: suiteName)
            let preferences = AppPreferences(defaults: defaults)
            preferences.configureDefaultMenuBarProviders(
                availableItemsByProvider:
                    store.availableMenuBarItemsByProvider
            )

            XCTAssertEqual(
                preferences.selectedMenuBarMetrics(for: .claude),
                [.weekly]
            )
            XCTAssertEqual(
                preferences.selectedMenuBarMetrics(for: .codex),
                [.weekly]
            )
            XCTAssertEqual(
                store.menuBarProviderReadings(
                    for: preferences.menuBarProviderConfigurations
                ).map(\.provider),
                ProviderID.allCases.filter(installedProviders.contains)
            )
            for provider in ProviderID.allCases {
                XCTAssertEqual(
                    store.isProviderVisibleInDashboard(provider),
                    installedProviders.contains(provider)
                )
            }
            let claudeFetches = await claude.fetchCallCount()
            let codexFetches = await codex.fetchCallCount()
            XCTAssertEqual(
                claudeFetches,
                installedProviders.contains(.claude) ? 1 : 0
            )
            XCTAssertEqual(
                codexFetches,
                installedProviders.contains(.codex) ? 1 : 0
            )

            defaults.removePersistentDomain(forName: suiteName)
        }
    }

    func testUntrackedProviderIsNeitherFetchedNorShown() async {
        let claude = CountingProvider(
            id: .claude,
            result: .success(snapshot(
                provider: .claude,
                session: 20,
                weekly: 35
            ))
        )
        let codex = CountingProvider(
            id: .codex,
            result: .success(snapshot(
                provider: .codex,
                session: 81,
                weekly: 42
            ))
        )
        let store = UsageStore(
            providers: [claude, codex],
            availabilityChecker: FixedProviderAvailabilityChecker(),
            trackedProviderIDs: [.claude]
        )

        await store.refresh()
        let claudeFetches = await claude.fetchCallCount()
        let codexFetches = await codex.fetchCallCount()

        XCTAssertEqual(claudeFetches, 1)
        XCTAssertEqual(codexFetches, 0)
        XCTAssertTrue(store.isProviderVisibleInDashboard(.claude))
        XCTAssertFalse(store.isProviderVisibleInDashboard(.codex))
    }

    func testEnablingTrackingRefreshesOnlyTheNewProvider() async {
        let claude = CountingProvider(
            id: .claude,
            result: .success(snapshot(
                provider: .claude,
                session: 20,
                weekly: 35
            ))
        )
        let codex = CountingProvider(
            id: .codex,
            result: .success(snapshot(
                provider: .codex,
                session: 81,
                weekly: 42
            ))
        )
        let store = UsageStore(
            providers: [claude, codex],
            availabilityChecker: FixedProviderAvailabilityChecker(),
            trackedProviderIDs: [.claude]
        )
        store.start()
        await store.refresh()

        store.setTrackedProviders([.claude, .codex])
        await Task.yield()
        await store.refresh(providerIDs: [.codex])

        let claudeFetches = await claude.fetchCallCount()
        let codexFetches = await codex.fetchCallCount()
        XCTAssertEqual(claudeFetches, 1)
        XCTAssertEqual(codexFetches, 1)
        store.stop()
    }

    func testInstalledButLoggedOutProviderRemainsVisible() async {
        let store = UsageStore(
            providers: [
                SequencedProvider(
                    id: .claude,
                    results: [.failure(ProviderFailure(
                        .authentication,
                        "Not logged in. Run `claude` to authenticate."
                    ))]
                )
            ],
            availabilityChecker: FixedProviderAvailabilityChecker(
                installed: [.claude]
            )
        )

        await store.refresh()

        XCTAssertTrue(store.isProviderVisibleInDashboard(.claude))
        XCTAssertEqual(
            store.states[.claude]?.failure?.kind,
            .authentication
        )
        XCTAssertEqual(
            store.menuBarProviderReadings(
                for: [
                    MenuBarProviderConfiguration(
                        provider: .claude,
                        metrics: [.session]
                    )
                ]
            ),
            [
                MenuBarProviderReadings(
                    provider: .claude,
                    selectedMetrics: [.session],
                    readings: []
                )
            ]
        )
    }

    func testRefreshIntervalCanBeChangedWithoutRecreatingTheStore() {
        let store = UsageStore(
            providers: [],
            availabilityChecker: FixedProviderAvailabilityChecker()
        )

        XCTAssertEqual(store.refreshInterval, .fiveMinutes)

        store.setRefreshInterval(.thirtyMinutes)

        XCTAssertEqual(store.refreshInterval, .thirtyMinutes)
    }

    func testRemainingUsageIsBoundedToARealPercentage() {
        XCTAssertEqual(
            UsageDisplayMode.remaining.displayedPercent(from: 62),
            38
        )
        XCTAssertEqual(
            UsageDisplayMode.remaining.displayedPercent(from: 140),
            0
        )
        XCTAssertEqual(
            UsageDisplayMode.remaining.displayedPercent(from: -10),
            100
        )
    }

    func testRemainingUsageIsTheFirstAndDefaultDisplayOption() {
        XCTAssertEqual(UsageDisplayMode.defaultSelection, .remaining)
        XCTAssertEqual(UsageDisplayMode.allCases, [.remaining, .used])
    }

    func testRecommendedOrderPrioritizesHigherRemainingWeeklyQuotaPerHour() async {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        // Equal $20 plans, all weekly:
        // Codex: 50% left, resets in 120h -> lowest $/hr
        // Claude: 30% left, resets in 12h -> highest $/hr (first!)
        // Grok: 80% left, resets in 72h -> middle $/hr (second!)
        let store = UsageStore(
            providers: [
                SequencedProvider(
                    id: .codex,
                    results: [.success(ProviderSnapshot(
                        provider: .codex,
                        planName: "Plus",
                        windows: [
                            QuotaWindow(
                                kind: .weekly,
                                usedPercent: 50,
                                resetsAt: now.addingTimeInterval(120 * 3_600)
                            )
                        ],
                        fetchedAt: now
                    ))]
                ),
                SequencedProvider(
                    id: .claude,
                    results: [.success(ProviderSnapshot(
                        provider: .claude,
                        planName: "Pro",
                        windows: [
                            QuotaWindow(
                                kind: .weekly,
                                usedPercent: 70,
                                resetsAt: now.addingTimeInterval(12 * 3_600)
                            )
                        ],
                        fetchedAt: now
                    ))]
                ),
                SequencedProvider(
                    id: .grok,
                    results: [.success(ProviderSnapshot(
                        provider: .grok,
                        planName: nil,
                        windows: [
                            QuotaWindow(
                                kind: .weekly,
                                usedPercent: 20,
                                resetsAt: now.addingTimeInterval(72 * 3_600)
                            )
                        ],
                        fetchedAt: now
                    ))]
                )
            ],
            availabilityChecker: FixedProviderAvailabilityChecker()
        )
        await store.refresh()

        let configs = [
            MenuBarProviderConfiguration(provider: .codex, metrics: [.weekly]),
            MenuBarProviderConfiguration(provider: .claude, metrics: [.weekly]),
            MenuBarProviderConfiguration(provider: .grok, metrics: [.weekly])
        ]

        let recommended = store.menuBarProviderReadings(
            for: configs,
            displayMode: .remaining,
            orderMode: .recommended,
            now: now
        )
        XCTAssertEqual(recommended.map(\.provider), [.claude, .grok, .codex])

        let manual = store.menuBarProviderReadings(
            for: configs,
            displayMode: .remaining,
            orderMode: .manual,
            now: now
        )
        XCTAssertEqual(manual.map(\.provider), [.codex, .claude, .grok])
    }

    func testRecommendedOrderWeightsByDetectedPlanTier() async {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        // Claude Pro ($20/mo): 50% left, resets in 24h -> $0.097/hr
        // Codex Pro 200 ($200/mo): 50% left, resets in 120h -> $0.194/hr
        // Even though Claude resets 5x sooner, Codex's 10x larger plan has 2x
        // more value per hour at risk, so Codex should come first.
        let store = UsageStore(
            providers: [
                SequencedProvider(
                    id: .claude,
                    results: [.success(ProviderSnapshot(
                        provider: .claude,
                        planName: "Pro",
                        windows: [
                            QuotaWindow(
                                kind: .weekly,
                                usedPercent: 50,
                                resetsAt: now.addingTimeInterval(24 * 3_600)
                            )
                        ],
                        fetchedAt: now
                    ))]
                ),
                SequencedProvider(
                    id: .codex,
                    results: [.success(ProviderSnapshot(
                        provider: .codex,
                        planName: "Pro 200",
                        windows: [
                            QuotaWindow(
                                kind: .weekly,
                                usedPercent: 50,
                                resetsAt: now.addingTimeInterval(120 * 3_600)
                            )
                        ],
                        fetchedAt: now
                    ))]
                )
            ],
            availabilityChecker: FixedProviderAvailabilityChecker()
        )
        await store.refresh()

        let configs = [
            MenuBarProviderConfiguration(provider: .claude, metrics: [.weekly]),
            MenuBarProviderConfiguration(provider: .codex, metrics: [.weekly])
        ]

        let recommended = store.menuBarProviderReadings(
            for: configs,
            displayMode: .remaining,
            orderMode: .recommended,
            now: now
        )
        XCTAssertEqual(recommended.map(\.provider), [.codex, .claude])
    }

    func testRecommendedOrderDemotesSessionExhaustedAndWeeklyExhaustedProviders() async {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        // Claude: 60% weekly left resetting in 6h, BUT session is 100% used!
        // Codex: 20% weekly left resetting in 48h, session usable -> should be first!
        // Grok: 0% weekly left resetting in 2h -> exhausted, below session-blocked!
        // Devin: no snapshot -> last!
        let store = UsageStore(
            providers: [
                SequencedProvider(
                    id: .claude,
                    results: [.success(ProviderSnapshot(
                        provider: .claude,
                        planName: nil,
                        windows: [
                            QuotaWindow(
                                kind: .session,
                                usedPercent: 100,
                                resetsAt: now.addingTimeInterval(2 * 3_600)
                            ),
                            QuotaWindow(
                                kind: .weekly,
                                usedPercent: 40,
                                resetsAt: now.addingTimeInterval(6 * 3_600)
                            )
                        ],
                        fetchedAt: now
                    ))]
                ),
                SequencedProvider(
                    id: .codex,
                    results: [.success(ProviderSnapshot(
                        provider: .codex,
                        planName: nil,
                        windows: [
                            QuotaWindow(
                                kind: .session,
                                usedPercent: 25,
                                resetsAt: now.addingTimeInterval(4 * 3_600)
                            ),
                            QuotaWindow(
                                kind: .weekly,
                                usedPercent: 80,
                                resetsAt: now.addingTimeInterval(48 * 3_600)
                            )
                        ],
                        fetchedAt: now
                    ))]
                ),
                SequencedProvider(
                    id: .grok,
                    results: [.success(ProviderSnapshot(
                        provider: .grok,
                        planName: nil,
                        windows: [
                            QuotaWindow(
                                kind: .weekly,
                                usedPercent: 100,
                                resetsAt: now.addingTimeInterval(2 * 3_600)
                            )
                        ],
                        fetchedAt: now
                    ))]
                )
            ],
            availabilityChecker: FixedProviderAvailabilityChecker()
        )
        await store.refresh()

        let configs = [
            MenuBarProviderConfiguration(provider: .devin, metrics: [.weekly]),
            MenuBarProviderConfiguration(provider: .grok, metrics: [.weekly]),
            MenuBarProviderConfiguration(provider: .claude, metrics: [.weekly]),
            MenuBarProviderConfiguration(provider: .codex, metrics: [.weekly])
        ]

        let recommended = store.menuBarProviderReadings(
            for: configs,
            displayMode: .remaining,
            orderMode: .recommended,
            now: now
        )
        XCTAssertEqual(
            recommended.map(\.provider),
            [.codex, .claude, .grok, .devin]
        )
    }

    func testRecommendedOrderClampsVeryShortResetWindowsToOneHour() async {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        // Claude: 2% left, resets in 5 minutes -> clamped to 1h -> 2 %/hr
        // Codex: 40% left, resets in 4 hours -> 10 %/hr (should beat tiny sliver)
        let store = UsageStore(
            providers: [
                SequencedProvider(
                    id: .claude,
                    results: [.success(ProviderSnapshot(
                        provider: .claude,
                        planName: nil,
                        windows: [
                            QuotaWindow(
                                kind: .weekly,
                                usedPercent: 98,
                                resetsAt: now.addingTimeInterval(5 * 60)
                            )
                        ],
                        fetchedAt: now
                    ))]
                ),
                SequencedProvider(
                    id: .codex,
                    results: [.success(ProviderSnapshot(
                        provider: .codex,
                        planName: nil,
                        windows: [
                            QuotaWindow(
                                kind: .weekly,
                                usedPercent: 60,
                                resetsAt: now.addingTimeInterval(4 * 3_600)
                            )
                        ],
                        fetchedAt: now
                    ))]
                )
            ],
            availabilityChecker: FixedProviderAvailabilityChecker()
        )
        await store.refresh()

        let configs = [
            MenuBarProviderConfiguration(provider: .claude, metrics: [.weekly]),
            MenuBarProviderConfiguration(provider: .codex, metrics: [.weekly])
        ]

        let recommended = store.menuBarProviderReadings(
            for: configs,
            displayMode: .remaining,
            orderMode: .recommended,
            now: now
        )
        XCTAssertEqual(recommended.map(\.provider), [.codex, .claude])
    }

    private func snapshot(
        provider: ProviderID,
        session: Double,
        weekly: Double
    ) -> ProviderSnapshot {
        ProviderSnapshot(
            provider: provider,
            planName: nil,
            windows: [
                QuotaWindow(
                    kind: .session,
                    usedPercent: session,
                    resetsAt: nil
                ),
                QuotaWindow(
                    kind: .weekly,
                    usedPercent: weekly,
                    resetsAt: nil
                )
            ],
            fetchedAt: Date()
        )
    }
}
