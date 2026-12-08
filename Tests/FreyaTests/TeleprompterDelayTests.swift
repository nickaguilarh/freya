import XCTest

@MainActor
private final class ManualScheduler: SchedulerPort {
    private(set) var delays: [Duration] = []
    private var works: [@MainActor () -> Void] = []
    private var cancelled: Set<Int> = []

    func schedule(after delay: Duration, _ work: @escaping @MainActor () -> Void) -> () -> Void {
        delays.append(delay)
        works.append(work)
        let index = works.count - 1
        return { [weak self] in self?.cancelled.insert(index) }
    }

    var pendingCount: Int { works.indices.filter { !cancelled.contains($0) }.count }

    /// Fires every job that was not cancelled (a cancelled Task.sleep never calls its work).
    func fireAll() {
        for index in works.indices where !cancelled.contains(index) { works[index]() }
    }
}

@MainActor
final class TeleprompterDelayTests: XCTestCase {
    private var settings: AppSettings!
    private var scheduler: ManualScheduler!
    private var session: TeleprompterSession!

    override func setUp() {
        settings = AppSettings(store: InMemoryPreferencesStore(), secrets: InMemorySecretStore())
        settings.update { $0.teleprompter.script = "Hello world" }
        scheduler = ManualScheduler()
        session = TeleprompterSession(settings: settings, scheduler: scheduler)
    }

    // MARK: Config

    func testStartDelayDefaultsToTwoSeconds() {
        XCTAssertEqual(TeleprompterConfig().startDelay, 2.0)
    }

    func testOldSavedDataFallsBackToTheDefaultDelay() throws {
        let json = Data(#"{"teleprompter":{"speed":1.5,"script":"hi"}}"#.utf8)
        let config = try JSONDecoder().decode(Preferences.self, from: json).teleprompter
        XCTAssertEqual(config.startDelay, 2.0)
        XCTAssertEqual(config.speed, 1.5)
    }

    func testStartDelayIsClamped() throws {
        let high = Data(#"{"teleprompter":{"startDelay":99}}"#.utf8)
        let low = Data(#"{"teleprompter":{"startDelay":-3}}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(Preferences.self, from: high).teleprompter.startDelay, 10)
        XCTAssertEqual(try JSONDecoder().decode(Preferences.self, from: low).teleprompter.startDelay, 0)
    }

    func testStartDelayRoundTrips() throws {
        var preferences = Preferences()
        preferences.teleprompter.startDelay = 3.5
        let decoded = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(preferences))
        XCTAssertEqual(decoded.teleprompter.startDelay, 3.5)
    }

    // MARK: Session

    func testStartWaitsForTheDelayBeforePlaying() {
        session.start()
        XCTAssertTrue(session.isPrompting)
        XCTAssertTrue(session.isWaiting)
        XCTAssertFalse(session.isPlaying)
        XCTAssertTrue(session.isRunning)
        XCTAssertEqual(scheduler.delays, [.seconds(2)])

        scheduler.fireAll()
        XCTAssertFalse(session.isWaiting)
        XCTAssertTrue(session.isPlaying)
    }

    func testLoadingAReplyAlsoWaits() {
        session.load(script: "A reply")
        XCTAssertTrue(session.isWaiting)
        XCTAssertFalse(session.isPlaying)
    }

    func testZeroDelayPlaysImmediatelyWithoutScheduling() {
        settings.update { $0.teleprompter.startDelay = 0 }
        session.start()
        XCTAssertTrue(session.isPlaying)
        XCTAssertFalse(session.isWaiting)
        XCTAssertTrue(scheduler.delays.isEmpty)
    }

    func testPausingDuringTheDelayCancelsIt() {
        session.start()
        session.togglePlay()
        XCTAssertFalse(session.isWaiting)
        XCTAssertFalse(session.isRunning)
        XCTAssertEqual(scheduler.pendingCount, 0)
        scheduler.fireAll()
        XCTAssertFalse(session.isPlaying, "a cancelled delay never starts the text")
    }

    func testPlayAfterPauseWaitsAgain() {
        session.start()
        scheduler.fireAll()
        session.togglePlay()
        XCTAssertFalse(session.isRunning)
        session.togglePlay()
        XCTAssertTrue(session.isWaiting)
        XCTAssertEqual(scheduler.delays.count, 2)
    }

    func testRestartDuringTheDelayDoesNotStackTimers() {
        session.start()
        session.restart()
        XCTAssertEqual(scheduler.pendingCount, 1)
        scheduler.fireAll()
        XCTAssertTrue(session.isPlaying)
    }

    func testEditingAndHidingCancelTheDelay() {
        session.start()
        session.edit()
        XCTAssertFalse(session.isWaiting)
        XCTAssertEqual(scheduler.pendingCount, 0)

        session.start()
        session.pauseBecauseHidden()
        XCTAssertFalse(session.isWaiting)
        XCTAssertEqual(scheduler.pendingCount, 0)
    }

    func testChangingTheDelayAppliesToTheNextStart() {
        session.start()
        settings.update { $0.teleprompter.startDelay = 5 }
        XCTAssertEqual(scheduler.delays, [.seconds(2)])
        session.restart()
        XCTAssertEqual(scheduler.delays.last, .seconds(5))
    }

    // MARK: Geometry

    func testFirstLineStartsAtTheViewportCentre() {
        // Viewport 100 high, 20 high lines: 40 above the first line puts its centre (40 + 10) at 50.
        XCTAssertEqual(TeleprompterGeometry.topPadding(viewportHeight: 100, lineHeight: 20), 40)
        XCTAssertEqual(TeleprompterGeometry.readingLineY(viewportHeight: 100), 50)
    }

    func testPaddingNeverGoesNegative() {
        XCTAssertEqual(TeleprompterGeometry.topPadding(viewportHeight: 10, lineHeight: 40), 0)
    }

    func testMaxOffsetPutsTheLastLineOnTheReadingLine() {
        XCTAssertEqual(TeleprompterGeometry.maxOffset(contentHeight: 200, lineHeight: 20), 180)
        XCTAssertEqual(TeleprompterGeometry.maxOffset(contentHeight: 10, lineHeight: 20), 0)
    }

    func testLineIndexAtOffset() {
        XCTAssertEqual(TeleprompterGeometry.lineIndex(atOffset: 0, lineHeight: 20), 0)
        XCTAssertEqual(TeleprompterGeometry.lineIndex(atOffset: 61, lineHeight: 20), 3)
        XCTAssertEqual(TeleprompterGeometry.lineIndex(atOffset: -5, lineHeight: 20), 0)
        XCTAssertEqual(TeleprompterGeometry.lineIndex(atOffset: 50, lineHeight: 0), 0)
    }
}
