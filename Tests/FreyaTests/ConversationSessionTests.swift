import XCTest

@MainActor
private final class Mic: SpeechRecognizing {
    var started = 0, stopped = 0
    var onUpdate: ((String, Bool) -> Void)?
    var onFailure: ((DictationError) -> Void)?
    func start(locale: Locale, onUpdate: @escaping (String, Bool) -> Void, onFailure: @escaping (DictationError) -> Void) {
        started += 1; self.onUpdate = onUpdate; self.onFailure = onFailure
    }
    func stop() { stopped += 1 }
}

@MainActor
private final class Speaker: SpeechSynthesizing {
    var spoken: [String] = []
    var finish: (() -> Void)?
    var stopped = 0
    func speak(_ text: String, language: String?, onFinished: @escaping () -> Void) { spoken.append(text); finish = onFinished }
    func stop() { stopped += 1; finish = nil }
}

@MainActor
private final class Brain: AssistantPort {
    var reply = ["Hi **there**"]
    var failure: Error?
    func reply(to history: [ChatMessage]) -> AsyncThrowingStream<String, Error> {
        let reply = reply, failure = failure
        return AsyncThrowingStream { c in
            for r in reply { c.yield(r) }
            c.finish(throwing: failure)
        }
    }
}

@MainActor
final class ConversationSessionTests: XCTestCase {
    private var mic: Mic!
    private var speaker: Speaker!
    private var brain: Brain!
    private var chat: ChatSession!
    private var conversation: ConversationSession!
    private var activity: InMemoryVoiceActivity!
    private var bargeInEnabled = true

    override func setUp() {
        activity = InMemoryVoiceActivity()
        bargeInEnabled = true
        mic = Mic(); speaker = Speaker(); brain = Brain()
        chat = ChatSession(assistant: brain, flushInterval: .zero)
        let dictation = DictationSession(recognizer: mic, silenceTimeout: 10, noSpeechTimeout: 10)
        conversation = ConversationSession(dictation: dictation, chat: chat, speaker: speaker,
                                           speaksReplies: { true }, language: { nil },
                                           activity: activity, bargeIn: { [unowned self] in bargeInEnabled })
        chat.onReplyFinished = { [unowned conversation] in conversation?.replyArrived($0) }
    }

    private func waitUntil(_ condition: @autoclosure () -> Bool) async {
        for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func testListensThenSendsWhenTheUserStopsThenSpeaksThenListensAgain() async {
        conversation.start()
        XCTAssertEqual(conversation.phase, .listening)

        mic.onUpdate?("how are you", true) // recognizer says the sentence is final
        await waitUntil(self.conversation.phase == .speaking)

        XCTAssertEqual(chat.messages.first?.text, "how are you")
        XCTAssertEqual(speaker.spoken, ["Hi there"], "Markdown is stripped before speaking")

        speaker.finish?()
        XCTAssertEqual(conversation.phase, .listening)
        XCTAssertEqual(mic.started, 2)
    }

    private func reachSpeaking() async {
        conversation.start()
        mic.onUpdate?("hello", true)
        await waitUntil(self.conversation.phase == .speaking)
    }

    func testSpeakingOverTheReplyCutsTheAudioAndListensAgain() async {
        await reachSpeaking()
        XCTAssertTrue(activity.isRunning)
        let stoppedBefore = speaker.stopped

        activity.trigger()

        XCTAssertEqual(conversation.phase, .listening)
        XCTAssertEqual(speaker.stopped, stoppedBefore + 1)
        XCTAssertFalse(activity.isRunning)
        XCTAssertEqual(mic.started, 2)
    }

    func testNoBargeInWhenTheFlagIsOff() async {
        bargeInEnabled = false
        await reachSpeaking()
        XCTAssertEqual(activity.starts, 0)
        XCTAssertEqual(conversation.phase, .speaking)
    }

    func testPushToTalkNeverUsesBargeIn() async {
        conversation.start(continuous: false)
        mic.onUpdate?("hello", true)
        await waitUntil(self.conversation.phase == .speaking)
        XCTAssertEqual(activity.starts, 0)
        speaker.finish?()
        XCTAssertEqual(conversation.phase, .idle)
    }

    func testAnInterruptionFromAnOldConversationIsIgnored() async {
        await reachSpeaking()
        conversation.stop()
        XCTAssertFalse(activity.isRunning, "stop turns the detector off")
        activity.trigger()
        XCTAssertEqual(conversation.phase, .idle)

        await reachSpeaking() // a new conversation (new generation) is speaking again
        XCTAssertEqual(activity.starts, 2)
        activity.trigger()
        XCTAssertEqual(conversation.phase, .listening)
    }

    func testFinishingTheReplyTurnsTheDetectorOff() async {
        await reachSpeaking()
        speaker.finish?()
        XCTAssertFalse(activity.isRunning)
        XCTAssertEqual(conversation.phase, .listening)
    }

    func testSkipSpeechCutsOnlyTheAudio() async {
        await reachSpeaking()
        conversation.skipSpeech()
        XCTAssertEqual(conversation.phase, .listening)
        XCTAssertFalse(activity.isRunning)
    }

    func testRecognizerFailureTurnsTheDetectorOff() async {
        await reachSpeaking()
        conversation.skipSpeech()
        mic.onFailure?(.permissionDenied)
        XCTAssertEqual(conversation.phase, .idle)
        XCTAssertFalse(activity.isRunning)
    }

    func testTheUserMessageCarriesTheVoiceNote() async {
        await reachSpeaking()
        XCTAssertEqual(chat.messages.first?.context, ConversationSession.voiceNote)
        XCTAssertTrue(ConversationSession.voiceNote.contains("1–3 frases cortas"))
    }

    func testStopEndsEverythingAndReleasesMicAndSpeaker() {
        conversation.start()
        conversation.stop()
        XCTAssertEqual(conversation.phase, .idle)
        XCTAssertGreaterThanOrEqual(mic.stopped, 1)
        XCTAssertEqual(speaker.stopped, 1)
    }

    func testSilenceWithoutWordsEndsTheConversation() async {
        let dictation = DictationSession(recognizer: mic, silenceTimeout: 10, noSpeechTimeout: 0.03)
        conversation = ConversationSession(dictation: dictation, chat: chat, speaker: speaker,
                                           speaksReplies: { true }, language: { nil },
                                           activity: InMemoryVoiceActivity(), bargeIn: { true })
        conversation.start()
        await waitUntil(self.conversation.phase == .idle)
        XCTAssertEqual(conversation.phase, .idle)
    }

    func testAnAssistantErrorEndsTheConversation() async {
        brain.reply = []
        brain.failure = AssistantError.emptyReply
        conversation.start()
        mic.onUpdate?("hello", true)
        await waitUntil(self.conversation.phase == .idle)
        XCTAssertEqual(conversation.phase, .idle)
    }

    func testRecognizerFailureStopsAndExplains() {
        conversation.start()
        mic.onFailure?(.permissionDenied)
        XCTAssertEqual(conversation.phase, .idle)
        XCTAssertNotNil(conversation.errorMessage)
    }

    func testNotSpeakingRepliesListensStraightAway() async {
        let dictation = DictationSession(recognizer: mic, silenceTimeout: 10, noSpeechTimeout: 10)
        conversation = ConversationSession(dictation: dictation, chat: chat, speaker: speaker,
                                           speaksReplies: { false }, language: { nil },
                                           activity: InMemoryVoiceActivity(), bargeIn: { true })
        chat.onReplyFinished = { [unowned conversation] in conversation?.replyArrived($0) }
        conversation.start()
        mic.onUpdate?("hello", true)
        await waitUntil(self.mic.started == 2)
        XCTAssertEqual(conversation.phase, .listening)
        XCTAssertTrue(speaker.spoken.isEmpty)
    }
}

final class PushToTalkDetectorTests: XCTestCase {
    func testPressAndReleaseOfTheChosenKey() {
        var d = PushToTalkDetector(key: .rightOption)
        XCTAssertEqual(d.handle(keyCode: 61, flagIsSet: true), true)
        XCTAssertEqual(d.handle(keyCode: 61, flagIsSet: false), false)
    }

    func testOtherKeysAreIgnored() {
        var d = PushToTalkDetector(key: .rightOption)
        XCTAssertNil(d.handle(keyCode: 58, flagIsSet: true), "left Option")
        XCTAssertNil(d.handle(keyCode: 54, flagIsSet: true), "right Command")
    }

    func testReleaseIsReportedEvenIfAnotherOptionKeyKeepsTheFlag() {
        var d = PushToTalkDetector(key: .rightOption)
        _ = d.handle(keyCode: 61, flagIsSet: true)
        XCTAssertEqual(d.handle(keyCode: 61, flagIsSet: true), false)
    }

    func testOffNeverFires() {
        var d = PushToTalkDetector(key: .off)
        XCTAssertNil(d.handle(keyCode: 61, flagIsSet: true))
    }
}

@MainActor
final class PushToTalkTests: XCTestCase {
    func testHoldOpensListensAndReleaseSends() async {
        let mic = Mic()
        let chat = ChatSession(assistant: Brain(), flushInterval: .zero)
        let conversation = ConversationSession(dictation: DictationSession(recognizer: mic, silenceTimeout: 10, noSpeechTimeout: 10),
                                               chat: chat, speaker: Speaker(), speaksReplies: { false }, language: { nil },
                                           activity: InMemoryVoiceActivity(), bargeIn: { true })
        chat.onReplyFinished = { conversation.replyArrived($0) }
        var activated = 0
        let ptt = PushToTalk(conversation: conversation, holdDelay: .milliseconds(10)) { activated += 1 }

        ptt.keyChanged(isDown: true)
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(activated, 1)
        XCTAssertEqual(conversation.phase, .listening)

        mic.onUpdate?("hello", false)
        ptt.keyChanged(isDown: false)
        for _ in 0..<100 where conversation.phase != .idle { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(chat.messages.first?.text, "hello")
        XCTAssertEqual(conversation.phase, .idle, "push-to-talk answers once, then ends")
    }

    func testAQuickTapDoesNothing() async {
        let mic = Mic()
        let chat = ChatSession(assistant: Brain(), flushInterval: .zero)
        let conversation = ConversationSession(dictation: DictationSession(recognizer: mic), chat: chat, speaker: Speaker(),
                                               speaksReplies: { false }, language: { nil },
                                           activity: InMemoryVoiceActivity(), bargeIn: { true })
        var activated = 0
        let ptt = PushToTalk(conversation: conversation, holdDelay: .milliseconds(60)) { activated += 1 }
        ptt.keyChanged(isDown: true)
        ptt.keyChanged(isDown: false)
        try? await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(activated, 0)
        XCTAssertEqual(conversation.phase, .idle)
    }
}

@MainActor
final class ConversationResilienceTests: XCTestCase {
    func testATransientRecognizerFailureIsRetriedInsteadOfEndingTheConversation() async {
        let mic = Mic()
        let chat = ChatSession(assistant: Brain(), flushInterval: .zero)
        let conversation = ConversationSession(dictation: DictationSession(recognizer: mic, silenceTimeout: 10, noSpeechTimeout: 10),
                                               chat: chat, speaker: Speaker(), speaksReplies: { false }, language: { nil },
                                           activity: InMemoryVoiceActivity(), bargeIn: { true })
        conversation.start()
        mic.onFailure?(.failed("Retry"))
        try? await Task.sleep(for: .milliseconds(900))
        XCTAssertEqual(conversation.phase, .listening)
        XCTAssertEqual(mic.started, 2)
    }

    func testItGivesUpAfterRepeatedFailures() async {
        let mic = Mic()
        let chat = ChatSession(assistant: Brain(), flushInterval: .zero)
        let conversation = ConversationSession(dictation: DictationSession(recognizer: mic, silenceTimeout: 10, noSpeechTimeout: 10),
                                               chat: chat, speaker: Speaker(), speaksReplies: { false }, language: { nil },
                                           activity: InMemoryVoiceActivity(), bargeIn: { true })
        conversation.start()
        for _ in 0..<3 {
            mic.onFailure?(.failed("Retry"))
            try? await Task.sleep(for: .milliseconds(800))
        }
        XCTAssertEqual(conversation.phase, .idle)
        XCTAssertNotNil(conversation.errorMessage)
    }
}
