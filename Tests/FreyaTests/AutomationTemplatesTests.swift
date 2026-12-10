import XCTest

final class AutomationTemplatesTests: XCTestCase {
    private func draft() -> Automation {
        Automation(id: UUID(), title: "", schedule: .manual, action: .reminder(text: ""), deliveries: [], toolPolicy: .readOnly,
                   projectID: nil, isEnabled: true, shortcutName: nil, lastRunAt: nil, lastResult: nil, lastError: nil,
                   createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0))
    }

    func testEveryTemplateIsValidAndKeepsDraftIdentity() {
        let base = draft()
        for template in AutomationTemplate.allCases {
            let built = template.build(from: base)
            XCTAssertEqual(built.id, base.id)
            XCTAssertEqual(built.title, template.title)
            XCTAssertEqual(AutomationScheduleDescription.issues(of: built), [], template.title)
            XCTAssertEqual(built.toolPolicy, ToolPolicy.readOnly)
        }
    }

    func testDailyDraftIsWeekdaysAtEight() {
        let built = AutomationTemplate.dailyDraft.build(from: draft())
        XCTAssertEqual(built.schedule, .daily(hour: 8, minute: 0, weekdays: [2, 3, 4, 5, 6]))
        XCTAssertEqual(built.deliveries, [.notification])
    }

    func testWeeklySummaryIsFridayAtFive() {
        let built = AutomationTemplate.weeklySummary.build(from: draft())
        XCTAssertEqual(AutomationScheduleDescription.describe(built.schedule), "Every Fri at 17:00")
    }

    func testStandUpIsAReminder() {
        let built = AutomationTemplate.standUpReminder.build(from: draft())
        guard case .reminder = built.action else { return XCTFail("expected a reminder") }
        XCTAssertEqual(built.deliveries, [.notification])
    }

    func testShortcutIsManualWithName() {
        let built = AutomationTemplate.shortcut.build(from: draft())
        XCTAssertEqual(built.schedule, .manual)
        XCTAssertNotNil(built.shortcutName)
    }

    func testDescriptions() {
        XCTAssertEqual(AutomationScheduleDescription.describe(.manual), "Manual")
        XCTAssertEqual(AutomationScheduleDescription.describe(.daily(hour: 9, minute: 5, weekdays: [])), "Every day at 09:05")
        XCTAssertEqual(AutomationScheduleDescription.describe(.daily(hour: 9, minute: 30, weekdays: [2, 3, 4, 5, 6])), "Weekdays at 09:30")
        XCTAssertEqual(AutomationScheduleDescription.describe(.daily(hour: 9, minute: 0, weekdays: [1, 7])), "Weekends at 09:00")
        XCTAssertEqual(AutomationScheduleDescription.describe(.daily(hour: 9, minute: 0, weekdays: [1, 4, 2])), "Every Mon, Wed, Sun at 09:00")
    }

    func testValidation() {
        var item = draft()
        XCTAssertFalse(AutomationScheduleDescription.isValid(item))
        item.title = "x"
        item.action = .tool(name: "list_tasks", argumentsJSON: "[1]")
        XCTAssertFalse(AutomationScheduleDescription.isValid(item))
        item.action = .tool(name: "list_tasks", argumentsJSON: "{\"a\":1}")
        XCTAssertTrue(AutomationScheduleDescription.isValid(item))
        item.shortcutName = "Bad Name"
        XCTAssertFalse(AutomationScheduleDescription.isValid(item))
    }

    func testSanitizedShortcutName() {
        XCTAssertEqual(AutomationScheduleDescription.sanitizedShortcutName("  Daily Plan!! "), "daily_plan")
        XCTAssertEqual(AutomationScheduleDescription.sanitizedShortcutName("***"), "")
    }
}
