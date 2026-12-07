import XCTest
@testable import Freya

@MainActor
private final class FakeRecognizer: SpeechRecognizing {
    var started = 0, stopped = 0
    var onUpdate: ((String, Bool) -> Void)?
    var onFailure: ((DictationError) -> Void)?

    func start(locale: Locale, onUpdate: @escaping (String, Bool) -> Void, onFailure: @escaping (DictationError) -> Void) {
        started += 1
        self.onUpdate = onUpdate
        self.onFailure = onFailure
    }
    func stop() { stopped += 1 }
}

@MainActor
final class DictationSessionTests: XCTestCase {
    private func make(timeout: TimeInterval = 0.05) -> (DictationSession, FakeRecognizer, () -> [String]) {
        let fake = FakeRecognizer()
        let session = DictationSession(recognizer: fake, silenceTimeout: timeout)
        var finished: [String] = []
        session.onFinished = { finished.append($0) }
        return (session, fake, { finished })
    }

    func testStartListensAndStopDeliversTranscript() {
        let (session, fake, finished) = make(timeout: 10)
        session.start()
        XCTAssertTrue(session.isListening)
        fake.onUpdate?("hello world", false)
        XCTAssertEqual(session.transcript, "hello world")
        session.stop()
        XCTAssertFalse(session.isListening)
        XCTAssertEqual(finished(), ["hello world"])
        XCTAssertEqual(fake.stopped, 1)
    }

    func testToggleStartsThenStops() {
        let (session, fake, _) = make(timeout: 10)
        session.toggle()
        XCTAssertEqual(fake.started, 1)
        session.toggle()
        XCTAssertFalse(session.isListening)
    }

    func testSilenceEndsDictation() async throws {
        let (session, fake, finished) = make()
        session.start()
        fake.onUpdate?("hi there", false)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(session.isListening)
        XCTAssertEqual(finished(), ["hi there"])
    }

    func testNewTextRestartsSilenceTimer() async throws {
        let (session, fake, _) = make(timeout: 0.15)
        session.start()
        fake.onUpdate?("one", false)
        try await Task.sleep(for: .milliseconds(100))
        fake.onUpdate?("one two", false)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(session.isListening, "the second update should have pushed the deadline back")
    }

    func testFinalResultFinishesImmediately() {
        let (session, fake, finished) = make(timeout: 10)
        session.start()
        fake.onUpdate?("done", true)
        XCTAssertFalse(session.isListening)
        XCTAssertEqual(finished(), ["done"])
    }

    func testEmptyTranscriptDoesNotFinish() {
        let (session, _, finished) = make(timeout: 10)
        session.start()
        session.stop()
        XCTAssertTrue(finished().isEmpty)
    }

    func testFailureSetsErrorAndStopsListening() {
        let (session, fake, finished) = make(timeout: 10)
        session.start()
        fake.onFailure?(.permissionDenied)
        XCTAssertFalse(session.isListening)
        XCTAssertNotNil(session.errorMessage)
        XCTAssertTrue(finished().isEmpty)
    }

    func testStartClearsPreviousErrorAndTranscript() {
        let (session, fake, _) = make(timeout: 10)
        session.start()
        fake.onFailure?(.unavailable)
        session.start()
        XCTAssertNil(session.errorMessage)
        XCTAssertEqual(session.transcript, "")
    }

    func testLateCallbacksFromEndedDictationAreIgnored() {
        let (session, fake, finished) = make(timeout: 10)
        session.start()
        let late = fake.onUpdate
        session.cancel()
        late?("ghost", true)
        XCTAssertTrue(finished().isEmpty)
        XCTAssertEqual(session.transcript, "")
    }
}
