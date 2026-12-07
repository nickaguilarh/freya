import XCTest
@testable import Freya

final class MarkdownTextTests: XCTestCase {
    func testBoldMarkersAreRemovedAndStyled() {
        let text = MarkdownText.attributed("I was created by **OpenAI**.")
        XCTAssertEqual(String(text.characters), "I was created by OpenAI.")
        XCTAssertTrue(text.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
    }

    func testHeadingsAndBulletsAreFlattened() {
        let flat = MarkdownText.flatten("# Title\n- one\n* two\nplain")
        XCTAssertEqual(flat, "**Title**\n• one\n• two\nplain")
    }

    func testCodeFencesKeepTheirLines() {
        let flat = MarkdownText.flatten("```swift\nlet a = 1\n```")
        XCTAssertEqual(flat, "`let a = 1`")
    }

    func testPlainTextIsUntouched() {
        XCTAssertEqual(String(MarkdownText.attributed("hello  world").characters), "hello  world")
    }
}
