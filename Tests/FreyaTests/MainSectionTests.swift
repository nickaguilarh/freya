import XCTest

final class MainSectionTests: XCTestCase {
    func testEverySectionHasATitleAndASymbol() {
        for section in MainSection.allCases {
            XCTAssertFalse(section.title.isEmpty)
            XCTAssertFalse(section.symbol.isEmpty)
        }
    }

    func testOnlyTasksHasAPanel() {
        XCTAssertEqual(MainSection.allCases.filter(\.hasPanel), [.tasks])
        XCTAssertEqual(MainSection.allCases, [.tasks, .history, .automations, .projects, .integrations])
    }

    func testIdsAreUnique() {
        XCTAssertEqual(Set(MainSection.allCases.map(\.id)).count, MainSection.allCases.count)
    }

    func testDefaultFlagsShowEverySection() {
        XCTAssertEqual(MainSection.enabled(in: FeatureFlags()), MainSection.allCases)
    }

    func testTheMainWindowIsOnByDefaultAndOldSettingsKeepLoading() throws {
        XCTAssertTrue(FeatureFlags().mainWindow)
        let old = try JSONDecoder().decode(FeatureFlags.self, from: Data(#"{"hoverToExpand":false}"#.utf8))
        XCTAssertTrue(old.mainWindow)
        let off = try JSONDecoder().decode(FeatureFlags.self, from: Data(#"{"mainWindow":false}"#.utf8))
        XCTAssertFalse(off.mainWindow)
    }
}
