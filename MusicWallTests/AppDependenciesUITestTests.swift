import Foundation
import Testing
@testable import MusicWall

struct AppDependenciesUITestTests {
    @Test
    func uiTestFixtures_matchAlbumFixturesBaseTrio() {
        #expect(UITestFixtures.baseTrio == AlbumFixtures.baseTrio)
    }

    @Test
    func utcDate_buildsMidnightUTC() {
        let date = UITestFixtures.utcDate(year: 2011, month: 11, day: 15)
        #expect(date == Date(timeIntervalSince1970: 1_321_315_200)) // 2011-11-15T00:00:00Z
    }

    @Test
    func uiTest_savedLibrary_seedsAlbumRecords() {
        let deps = AppDependencies.uiTest(scenario: .savedLibrary)
        let records = deps.preferencesStore.load([AlbumRecord].self, for: .albumRecordsItems)
        #expect(records == UITestFixtures.baseTrio)
    }

    @Test
    func uiTest_restoreFromBackup_seedsBackupIDsOnly() {
        let deps = AppDependencies.uiTest(scenario: .restoreFromBackup)
        let records = deps.preferencesStore.load([AlbumRecord].self, for: .albumRecordsItems)
        let backupIDs = deps.preferencesStore.load([String].self, for: .backupAlbumIDs)
        #expect(records == nil || records?.isEmpty == true)
        #expect(backupIDs == UITestFixtures.backupIDs)
    }

    @Test
    func uiTest_emptyCollection_seedsNoAlbums() {
        let deps = AppDependencies.uiTest(scenario: .emptyCollection)
        let records = deps.preferencesStore.load([AlbumRecord].self, for: .albumRecordsItems)
        let backupIDs = deps.preferencesStore.load([String].self, for: .backupAlbumIDs)
        #expect(records == nil || records?.isEmpty == true)
        #expect(backupIDs == nil || backupIDs?.isEmpty == true)
    }

    @Test
    func uiTest_loadScenario_parsesKnownRawValues() {
        let cases: [(UITestLoadScenario, String)] = [
            (.savedLibrary, "savedLibrary"),
            (.restoreFromBackup, "restoreFromBackup"),
            (.emptyCollection, "emptyCollection"),
        ]
        for (scenario, rawValue) in cases {
            #expect(scenario.rawValue == rawValue)
            let parsed = UITestLoadScenario.fromLaunchArguments(["-UITestLoadScenario", rawValue])
            #expect(parsed?.rawValue == scenario.rawValue)
        }
    }

    @Test
    func uiTest_loadScenario_unknownOrMissingValueReturnsNil() {
        #expect(UITestLoadScenario.fromLaunchArguments(["-UITestLoadScenario", "unknown"]) == nil)
        #expect(UITestLoadScenario.fromLaunchArguments(["-UITestLoadScenario"]) == nil)
        #expect(UITestLoadScenario.fromLaunchArguments([]) == nil)
    }
}
