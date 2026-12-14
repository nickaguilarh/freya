import XCTest

@MainActor
final class PreferencesTests: XCTestCase {
    func testRoundTripsThroughJSON() throws {
        var preferences = Preferences()
        preferences.ai.provider = .compatible
        preferences.features.streamReplies = false
        preferences.personalization.panelSize = .large
        let decoded = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(preferences))
        XCTAssertEqual(decoded, preferences)
    }

    func testOldSavedSettingsKeepWorkingWhenFieldsAreAdded() throws {
        let old = Data(#"{"features":{"hoverToExpand":false}}"#.utf8)
        let decoded = try JSONDecoder().decode(Preferences.self, from: old)
        XCTAssertFalse(decoded.features.hoverToExpand)
        XCTAssertTrue(decoded.features.autoCollapse, "missing keys fall back to defaults")
        XCTAssertEqual(decoded.ai, AIConfig())
    }

    func testOldSavedVoiceSettingsGetTheBargeInDefault() throws {
        let old = Data(#"{"features":{"speakReplies":false}}"#.utf8)
        let decoded = try JSONDecoder().decode(Preferences.self, from: old)
        XCTAssertTrue(decoded.features.voiceBargeIn, "missing key falls back to on")
        XCTAssertFalse(decoded.features.speakReplies, "a saved value is kept")
        XCTAssertTrue(FeatureFlags().speakReplies, "new installs read replies aloud")
        XCTAssertTrue(FeatureFlags().voiceBargeIn)
    }

    func testOldSavedDataGetsTheKokoroDefaults() throws {
        let decoded = try JSONDecoder().decode(Preferences.self, from: Data(#"{"features":{"voiceEngine":"apple"}}"#.utf8))
        XCTAssertEqual(decoded.features.speechVoice, .kokoro)
        XCTAssertEqual(decoded.features.kokoroVoice, "")
        XCTAssertEqual(decoded.features.openAIVoice, "nova")
        XCTAssertEqual(decoded.features.voiceEngine, .apple, "the speech-to-text engine is untouched")
        let saved = try JSONDecoder().decode(Preferences.self, from: Data(#"{"features":{"speechVoice":"openAI","kokoroVoice":"af_bella"}}"#.utf8))
        XCTAssertEqual(saved.features.speechVoice, .openAI)
        XCTAssertEqual(saved.features.kokoroVoice, "af_bella")
        let broken = try JSONDecoder().decode(Preferences.self, from: Data(#"{"features":{"speechVoice":"nope"}}"#.utf8))
        XCTAssertEqual(broken.features.speechVoice, .kokoro)
    }

    func testOpenAIUsesItsOwnBaseURL() {
        var ai = AIConfig()
        ai.compatibleBaseURL = "http://localhost:1234/v1"
        XCTAssertEqual(ai.baseURL, AIConfig.openAIBaseURL)
        ai.provider = .compatible
        XCTAssertEqual(ai.baseURL, "http://localhost:1234/v1")
    }

    func testBehaviorFollowsThePreferences() {
        var preferences = Preferences()
        preferences.personalization.hoverDelayMs = 300
        preferences.personalization.autoCollapseSeconds = 2.5
        preferences.features.hoverToExpand = false
        let behavior = preferences.behavior
        XCTAssertEqual(behavior.hoverDebounce, .milliseconds(300))
        XCTAssertEqual(behavior.autoCollapseDelay, .seconds(2.5))
        XCTAssertFalse(behavior.hoverToExpand)
        XCTAssertTrue(behavior.autoCollapse)
    }

    // MARK: AppSettings

    func testUpdatesAreSavedAndAnnounced() {
        let store = InMemoryPreferencesStore()
        let settings = AppSettings(store: store, secrets: InMemorySecretStore())
        var announced: Preferences?
        settings.onChange = { announced = $0 }

        settings.update { $0.features.showStatusDot = false }

        XCTAssertFalse(settings.preferences.features.showStatusDot)
        XCTAssertEqual(store.load(), settings.preferences)
        XCTAssertEqual(announced, settings.preferences)
    }

    func testNoOpUpdatesDoNothing() {
        let settings = AppSettings(store: InMemoryPreferencesStore(), secrets: InMemorySecretStore())
        var calls = 0
        settings.onChange = { _ in calls += 1 }
        settings.update { $0.features.hoverToExpand = true } // already true
        XCTAssertEqual(calls, 0)
    }

    func testTheTokenLivesInTheSecretStoreNotInPreferences() throws {
        let store = InMemoryPreferencesStore()
        let secrets = InMemorySecretStore()
        let settings = AppSettings(store: store, secrets: secrets)

        try settings.saveToken("  sk-secret \n")
        XCTAssertEqual(secrets.token(), "sk-secret", "trimmed")
        XCTAssertTrue(settings.hasToken)
        let saved = try String(data: JSONEncoder().encode(store.load()), encoding: .utf8)!
        XCTAssertFalse(saved.contains("sk-secret"))

        try settings.clearToken()
        XCTAssertNil(secrets.token())
        XCTAssertFalse(settings.hasToken)
    }

    func testResetRestoresDefaultsButKeepsTheToken() throws {
        let secrets = InMemorySecretStore(token: "sk-keep")
        let settings = AppSettings(store: InMemoryPreferencesStore(), secrets: secrets)
        settings.update { $0.personalization.dotColor = .pink }
        settings.reset()
        XCTAssertEqual(settings.preferences, Preferences())
        XCTAssertEqual(secrets.token(), "sk-keep")
    }

    func testAssistantConfigReflectsProviderAndFlags() {
        let settings = AppSettings(store: InMemoryPreferencesStore(), secrets: InMemorySecretStore())
        XCTAssertTrue(settings.assistantConfig.requiresToken)
        settings.update { $0.ai.provider = .compatible; $0.features.streamReplies = false }
        XCTAssertFalse(settings.assistantConfig.requiresToken)
        XCTAssertFalse(settings.assistantConfig.stream)
    }

    func testOnlyOpenAIHasItsModelListFiltered() {
        let settings = AppSettings(store: InMemoryPreferencesStore(), secrets: InMemorySecretStore())
        XCTAssertTrue(settings.assistantConfig.onlyChatModels)
        settings.update { $0.ai.provider = .compatible }
        XCTAssertFalse(settings.assistantConfig.onlyChatModels)
    }

    func testUserDefaultsStorePersistsAndFallsBackToDefaults() throws {
        let suite = "freya.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = UserDefaultsPreferencesStore(defaults: defaults)
        XCTAssertEqual(store.load(), Preferences())

        var preferences = Preferences()
        preferences.ai.model = "gpt-test"
        store.save(preferences)
        XCTAssertEqual(UserDefaultsPreferencesStore(defaults: defaults).load().ai.model, "gpt-test")

        defaults.set(Data("garbage".utf8), forKey: "freya.preferences")
        XCTAssertEqual(store.load(), Preferences(), "corrupt data must not crash")
    }

    func testKeychainRoundTrip() throws {
        let store = KeychainSecretStore(service: "com.freya.app.tests.\(UUID().uuidString)", account: "t")
        defer { try? store.setToken(nil) }

        XCTAssertNil(store.token())
        try store.setToken("sk-one")
        XCTAssertEqual(store.token(), "sk-one")
        try store.setToken("sk-two") // replace
        XCTAssertEqual(store.token(), "sk-two")
        try store.setToken(nil)
        XCTAssertNil(store.token())
        XCTAssertNoThrow(try store.setToken(nil), "removing nothing is fine")
    }
}

// MARK: - First launch

@MainActor
final class FirstRunTests: XCTestCase {
    private func makeSettings() -> AppSettings {
        AppSettings(store: InMemoryPreferencesStore(), secrets: InMemorySecretStore())
    }

    func testTheWelcomeHappensExactlyOnce() {
        let settings = makeSettings()
        XCTAssertTrue(settings.consumeFirstRun())
        XCTAssertFalse(settings.consumeFirstRun())
    }

    func testItIsRememberedAcrossLaunches() {
        let store = InMemoryPreferencesStore()
        _ = AppSettings(store: store, secrets: InMemorySecretStore()).consumeFirstRun()
        XCTAssertFalse(AppSettings(store: store, secrets: InMemorySecretStore()).consumeFirstRun())
    }

    func testSettingsSavedBeforeTheFlagExistedCountAsFirstRun() throws {
        let old = try JSONDecoder().decode(Preferences.self, from: Data(#"{"ai":{"model":"x"}}"#.utf8))
        XCTAssertFalse(old.hasOpenedSettings)
    }

    func testResettingDoesNotBringTheWelcomeBack() {
        let settings = makeSettings()
        _ = settings.consumeFirstRun()
        settings.update { $0.features.hoverToExpand = false }
        settings.reset()
        XCTAssertFalse(settings.consumeFirstRun())
        XCTAssertTrue(settings.preferences.features.hoverToExpand)
    }
}

// MARK: - Teleprompter

@MainActor
final class TeleprompterTests: XCTestCase {
    private var settings: AppSettings!
    private var session: TeleprompterSession!

    override func setUp() {
        settings = AppSettings(store: InMemoryPreferencesStore(), secrets: InMemorySecretStore())
        settings.update { $0.teleprompter.startDelay = 0 } // the delay has its own tests
        session = TeleprompterSession(settings: settings)
    }

    private func writeScript(_ text: String) { settings.update { $0.teleprompter.script = text } }

    func testLoadScriptReplacesScriptAndStartsReading() {
        writeScript("old")
        session.load(script: "A reply to read")
        XCTAssertEqual(session.script, "A reply to read")
        XCTAssertEqual(settings.preferences.teleprompter.script, "A reply to read")
        XCTAssertTrue(session.isPrompting)
        XCTAssertTrue(session.isPlaying)
    }

    // MARK: Config

    func testDefaultsAreSensible() {
        let config = TeleprompterConfig()
        XCTAssertEqual(config.speed, 1.0)
        XCTAssertEqual(config.pointsPerSecond, TeleprompterConfig.basePointsPerSecond)
        XCTAssertTrue(Preferences().features.teleprompter)
        XCTAssertTrue(Preferences().features.teleprompterStaysOpen)
    }

    func testSlackDefaultsAndOldDataDecoding() throws {
        XCTAssertNil(Preferences().slackChannel)
        let old = try JSONDecoder().decode(Preferences.self, from: Data(#"{"features":{"hoverToExpand":false}}"#.utf8))
        XCTAssertNil(old.slackChannel)
        var preferences = Preferences()
        preferences.slackChannel = "#general"
        let decoded = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(preferences))
        XCTAssertEqual(decoded.slackChannel, "#general")
    }

    func testSavedValuesOutOfRangeAreClamped() throws {
        let json = Data(#"{"teleprompter":{"speed":99,"fontSize":2,"script":"hi"}}"#.utf8)
        let config = try JSONDecoder().decode(Preferences.self, from: json).teleprompter
        XCTAssertEqual(config.speed, 3.0)
        XCTAssertEqual(config.fontSize, 16.0)
        XCTAssertEqual(config.script, "hi")
    }

    func testSpeedScalesTheScrollRate() {
        var config = TeleprompterConfig()
        config.speed = 2
        XCTAssertEqual(config.pointsPerSecond, 2 * TeleprompterConfig.basePointsPerSecond)
    }

    // MARK: Session

    func testCannotStartWithAnEmptyScript() {
        writeScript("  \n ")
        XCTAssertFalse(session.canStart)
        session.start()
        XCTAssertFalse(session.isPrompting)
    }

    func testStartBeginsPlayingFromTheTop() {
        writeScript("Hello world")
        session.record(offset: 50)
        session.start()
        XCTAssertTrue(session.isPrompting)
        XCTAssertTrue(session.isPlaying)
        XCTAssertEqual(session.offset, 0)
    }

    func testPlayPauseToggles() {
        writeScript("x")
        session.start()
        session.togglePlay()
        XCTAssertFalse(session.isPlaying)
        session.togglePlay()
        XCTAssertTrue(session.isPlaying)
    }

    func testFinishingStopsAndPlayRestarts() {
        writeScript("x")
        session.start()
        session.record(offset: 300)
        session.finish()
        XCTAssertTrue(session.isFinished)
        XCTAssertFalse(session.isPlaying)

        let restarts = session.restartCount
        session.togglePlay()
        XCTAssertFalse(session.isFinished)
        XCTAssertTrue(session.isPlaying)
        XCTAssertEqual(session.offset, 0)
        XCTAssertEqual(session.restartCount, restarts + 1)
    }

    func testHidingPausesButRemembersThePlace() {
        writeScript("x")
        session.start()
        session.record(offset: 120)
        session.pauseBecauseHidden()
        XCTAssertFalse(session.isPlaying)
        XCTAssertEqual(session.offset, 120)
        XCTAssertTrue(session.isPrompting, "back from the collapsed notch, still on the prompter")
    }

    func testEditingReturnsToTheEditor() {
        writeScript("x")
        session.start()
        session.edit()
        XCTAssertFalse(session.isPrompting)
        XCTAssertFalse(session.isPlaying)
    }

    func testSpeedChangesInQuarterStepsWithinTheRange() {
        session.changeSpeed(by: 1)
        XCTAssertEqual(settings.preferences.teleprompter.speed, 1.25)
        session.changeSpeed(by: -10)
        XCTAssertEqual(settings.preferences.teleprompter.speed, 0.5, "never below the minimum")
        session.changeSpeed(by: 100)
        XCTAssertEqual(settings.preferences.teleprompter.speed, 3.0, "never above the maximum")
    }

    func testWordCount() {
        writeScript("one two\nthree   four\n\nfive")
        XCTAssertEqual(session.wordCount, 5)
    }

    func testNegativeOffsetsAreIgnored() {
        session.record(offset: -40)
        XCTAssertEqual(session.offset, 0)
    }
}

final class ResponseLanguageTests: XCTestCase {
    func testAutomaticLeavesInstructionsUntouched() {
        let p = Personalization()
        XCTAssertEqual(p.applyingLanguage(to: "Be brief."), "Be brief.")
    }

    func testLanguageIsAppendedToTheSystemPrompt() {
        var p = Personalization()
        p.language = .spanish
        let result = p.applyingLanguage(to: "Be brief.")
        XCTAssertTrue(result.hasPrefix("Be brief.\n\n"))
        XCTAssertTrue(result.contains("Spanish"))
    }

    func testEmptyInstructionsStillGetTheDirective() {
        var p = Personalization()
        p.language = .french
        XCTAssertTrue(p.applyingLanguage(to: "  ").hasPrefix("Always reply in French"))
    }

    func testOldSavedDataDefaultsToAutomatic() throws {
        let p = try JSONDecoder().decode(Personalization.self, from: Data("{}".utf8))
        XCTAssertEqual(p.language, .auto)
    }
}
