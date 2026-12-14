import XCTest

@MainActor
private final class Voice: SpeechSynthesizing {
    var spoken: [String] = []
    var stopped = 0
    func speak(_ text: String, language: String?, onFinished: @escaping () -> Void) { spoken.append(text) }
    func stop() { stopped += 1 }
}

@MainActor
final class VoiceEngineTests: XCTestCase {
    func testAutomaticKokoroVoiceFollowsTheLanguage() {
        XCTAssertEqual(KokoroVoices.resolve(chosen: "", language: "es-MX"), "ef_dora")
        XCTAssertEqual(KokoroVoices.resolve(chosen: "", language: "ES"), "ef_dora")
        XCTAssertEqual(KokoroVoices.resolve(chosen: "", language: "en-US"), "af_heart")
        XCTAssertEqual(KokoroVoices.resolve(chosen: "", language: nil), "af_heart")
        XCTAssertEqual(KokoroVoices.resolve(chosen: "af_bella", language: "es-ES"), "af_bella", "a chosen voice wins")
        XCTAssertTrue(KokoroVoices.isSpanish("ef_dora"))
        XCTAssertFalse(KokoroVoices.isSpanish("af_bella"))
    }

    func testFakeVoiceModelDownloadsOnce() {
        let model = InMemoryVoiceModel()
        model.download()
        model.download()
        XCTAssertEqual(model.state, .downloading(progress: 0))
        XCTAssertEqual(model.downloads, 1)
        model.finish(.ready)
        model.download()
        XCTAssertEqual(model.downloads, 1)
        model.finish(.failed("offline"))
        model.download()
        XCTAssertEqual(model.downloads, 2, "a failed download can be retried")
    }

    func testRoutingSynthesizerPicksTheEngineFromTheSetting() {
        let apple = Voice(), openAI = Voice(), kokoro = Voice()
        var engine = SpeechVoiceEngine.kokoro
        let router = RoutingSynthesizer(apple: apple, openAI: openAI, kokoro: kokoro, engine: { engine })
        router.speak("a", language: nil, onFinished: {})
        engine = .openAI
        router.speak("b", language: nil, onFinished: {})
        engine = .apple
        router.speak("c", language: nil, onFinished: {})
        XCTAssertEqual(kokoro.spoken, ["a"])
        XCTAssertEqual(openAI.spoken, ["b"])
        XCTAssertEqual(apple.spoken, ["c"])
        XCTAssertEqual(kokoro.stopped, 1, "the engine that was speaking is stopped when the next reply starts")
        XCTAssertEqual(openAI.stopped, 1)
        router.stop()
        XCTAssertEqual(apple.stopped, 2, "stop() reaches the engine in use (one more from the first speak)")
    }

    func testNormalizerReadsNumbersInSpanish() {
        XCTAssertEqual(SpeechTextNormalizer.normalize("Tengo 25 años", language: "es"), "Tengo veinticinco años")
        XCTAssertEqual(SpeechTextNormalizer.normalize("Mide 3,5 metros", language: "es"), "Mide tres coma cinco metros")
        XCTAssertEqual(SpeechTextNormalizer.normalize("Son 1.250 soles", language: "es"), "Son mil doscientos cincuenta soles")
        XCTAssertEqual(SpeechTextNormalizer.normalize("Subió 10%", language: "es"), "Subió diez por ciento")
    }

    func testNormalizerReadsNumbersInEnglish() {
        XCTAssertEqual(SpeechTextNormalizer.normalize("I have 25 cats", language: "en"), "I have twenty-five cats")
        XCTAssertEqual(SpeechTextNormalizer.normalize("It costs 1,250", language: "en"), "It costs one thousand two hundred fifty")
        XCTAssertEqual(SpeechTextNormalizer.normalize("Pi is 3.14", language: "en"), "Pi is three point one four")
    }

    func testNormalizerLeavesWhatItDoesNotKnow() {
        XCTAssertEqual(SpeechTextNormalizer.normalize("Usa 4K y COVID19", language: "es"), "Usa 4K y COVID19")
        XCTAssertEqual(SpeechTextNormalizer.normalize("Hola, ¿qué tal?", language: "es"), "Hola, ¿qué tal?")
        XCTAssertEqual(SpeechTextNormalizer.normalize("Llama al 0123", language: "es"), "Llama al cero uno dos tres")
    }

    func testNormalizerExpandsAbbreviations() {
        XCTAssertEqual(SpeechTextNormalizer.normalize("El Dr. Pérez, etc.", language: "es"), "El doctor Pérez, etcétera.")
        XCTAssertEqual(SpeechTextNormalizer.normalize("Mr. Smith, e.g. tea", language: "en"), "mister Smith, for example tea")
    }

    func testVoiceTuningStaysInRange() {
        let loud = VoiceTuning(speed: 5, pitch: 40)
        XCTAssertEqual(loud.speed, 1.3)
        XCTAssertEqual(loud.pitch, 3)
        let slow = VoiceTuning(speed: 0.1, pitch: -40)
        XCTAssertEqual(slow.speed, 0.7)
        XCTAssertEqual(slow.pitch, -3)
        XCTAssertEqual(VoiceTuning().pitchCents, 0)
        XCTAssertEqual(VoiceTuning().pitchMultiplier, 1, accuracy: 0.0001)
        XCTAssertEqual(VoiceTuning(pitch: 1).pitchCents, 100)
        XCTAssertEqual(VoiceTuning(pitch: 12.0 / 4).pitchMultiplier, Float(pow(2.0, 0.25)), accuracy: 0.0001)
    }

    func testOldPreferencesGetNormalVoiceTuning() throws {
        let features = try JSONDecoder().decode(FeatureFlags.self, from: Data("{}".utf8))
        XCTAssertEqual(features.voiceTuning, VoiceTuning())
        XCTAssertEqual(features.openAIStyle, "")
        let wild = try JSONDecoder().decode(FeatureFlags.self, from: Data(#"{"voiceSpeed": 9, "voicePitch": -9}"#.utf8))
        XCTAssertEqual(wild.voiceSpeed, 1.3)
        XCTAssertEqual(wild.voicePitch, -3)
    }
}
