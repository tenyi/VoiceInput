//
//  VoiceInputTests.swift
//  VoiceInputTests
//
//  Created by Tenyi on 2026/2/14.
//

import Foundation
import Testing
import CoreGraphics
@testable import VoiceInput

@Suite(.serialized)
struct VoiceInputTests {
    @Test(arguments: [
        // 中文語句：轉換並移除多餘空格
        ("到時候可能要討論,比如說還沒做,對不對?", "到時候可能要討論，比如說還沒做，對不對？"),
        ("你好, 世界!好.", "你好，世界！好。"),
        ("寄 email, 然後看一下log.", "寄 email，然後看一下log。"),
        ("說明:先看 log.再重啟;完成", "說明：先看 log。再重啟；完成"),
        // 數字、時間、檔名、編號、刪節號與英文：維持原樣
        ("共 3,000 元,10:30 開會", "共 3,000 元，10:30 開會"),
        ("打開檔案.txt 和 a.txt", "打開檔案.txt 和 a.txt"),
        ("版本 2.5 在 https://a.com/b?c=1 下載", "版本 2.5 在 https://a.com/b?c=1 下載"),
        ("1.蘋果", "1.蘋果"),
        ("等等...", "等等..."),
        ("好的,謝謝\nHello, world.", "好的，謝謝\nHello, world."),
        ("Hello, world!", "Hello, world!")
    ])
    @MainActor
    func convertingToFullwidthPunctuation(input: String, expected: String) {
        #expect(input.convertingToFullwidthPunctuation() == expected)
    }

    /// 預設開啟，關閉後保留半形；非中文不轉換
    @Test
    @MainActor
    func viewModel_fullwidthPunctuation_followsSettingAndLanguage() throws {
        let suiteName = "TestDefaults-\(UUID().uuidString)"
        let mockDefaults = try #require(UserDefaults(suiteName: suiteName))
        defer { mockDefaults.removePersistentDomain(forName: suiteName) }
        let viewModel = VoiceInputViewModel(
            hotkeyManager: MockHotkeyManager(),
            audioEngine: MockAudioEngine(),
            inputSimulator: MockInputSimulator(),
            historyManager: HistoryManager(fileSystem: MockFileSystem()),
            llmSettingsViewModel: LLMSettingsViewModel(keychain: MockKeychain(), userDefaults: mockDefaults),
            modelManager: ModelManager(userDefaults: mockDefaults, fileSystem: MockFileSystem()),
            userDefaults: mockDefaults,
            clock: TestClock()
        )
        let process = try #require(viewModel.transcriptionManager.textProcessor)
        #expect(process("測試,完成") == "測試，完成")

        viewModel.selectedLanguage = "ja-JP"
        #expect(process("測試,完成") == "測試,完成")

        viewModel.selectedLanguage = "zh-TW"
        viewModel.useFullwidthPunctuation = false
        #expect(process("測試,完成") == "測試,完成")
        #expect(mockDefaults.object(forKey: "useFullwidthPunctuation") as? Bool == false)
    }

    @Test(arguments: [
        // 簡體：轉換
        ("语音输入,头发发展,干净", "語音輸入,頭髮發展,乾淨"),
        ("打开 API 后来", "打開 API 後來"),
        // 已是繁體：維持原樣
        ("三公里外的台灣", "三公里外的台灣"),
        ("干擾", "干擾"),
        ("姓范的同事 😀 café", "姓范的同事 😀 café"),
        ("", "")
    ])
    @MainActor
    func toTraditionalChinese_convertsOnlySimplifiedText(input: String, expected: String) {
        #expect(input.toTraditionalChinese() == expected)
    }

    @Test
    @MainActor
    func effectiveLLMConfig_usesBuiltInValuesWhenNoCustomProvider() async throws {
        // Use a temporary UserDefaults suite for testing to avoid pollution
        let suiteName = "TestDefaults-\(UUID().uuidString)"
        guard let mockDefaults = UserDefaults(suiteName: suiteName) else {
            throw NSError(domain: "VoiceInputTests", code: -1, userInfo: [NSLocalizedDescriptionKey: "Failed to create mock UserDefaults"])
        }
        mockDefaults.removePersistentDomain(forName: suiteName) // Ensure clean slate

        let mockKeychain = MockKeychain()
        // Pre-fill keychain to avoid race condition with didSet/debounce
        mockKeychain.save("built-in-key", service: "com.tenyi.voiceinput", account: "llmAPIKey.OpenAI")
        
        let llmSettings = LLMSettingsViewModel(keychain: mockKeychain, userDefaults: mockDefaults)
        llmSettings.llmPrompt = ""
        llmSettings.llmProvider = LLMProvider.openAI.rawValue
        // llmSettings.llmAPIKey = "built-in-key" // Removed, relying on loaded value
        llmSettings.llmURL = ""
        llmSettings.llmModel = "gpt-4o-mini"
        llmSettings.selectedCustomProviderId = nil
        
        // Force reload to ensure value is picked up
        llmSettings.loadAPIKey(for: .openAI)

        let config = llmSettings.resolveEffectiveConfiguration()

        print("DEBUG: config.provider = \(config.provider)")
        print("DEBUG: config.apiKey = \(config.apiKey)")
        print("DEBUG: config.model = \(config.model)")
        print("DEBUG: config.prompt = \(config.prompt)")

        #expect(config.provider == .openAI)
        #expect(config.apiKey == "built-in-key")
        #expect(config.model == "gpt-4o-mini")
        #expect(config.prompt == LLMSettingsViewModel.defaultLLMPrompt)
    }

    @Test
    @MainActor
    func customLLMProvider_legacyDataDecodesAsOpenAICompatible() throws {
        let legacyJSON = """
        [{"id":"\(UUID().uuidString)","name":"Old","url":"https://a.example.com","model":"m","prompt":""}]
        """
        let providers = try JSONDecoder().decode([CustomLLMProvider].self, from: Data(legacyJSON.utf8))
        #expect(providers.first?.apiFormat == .openAICompatible)

        let anthropic = CustomLLMProvider(name: "A", url: "u", model: "m", prompt: "", apiFormat: .anthropic)
        let roundTrip = try JSONDecoder().decode(CustomLLMProvider.self, from: JSONEncoder().encode(anthropic))
        #expect(roundTrip == anthropic)
    }

    @Test
    @MainActor
    func effectiveLLMConfig_customProviderWithEmptyPromptFallsBackToBuiltInOrDefaultPrompt() async throws {
        let custom = CustomLLMProvider(
            name: "MyCustom",
            url: "https://custom.example.com/v1/chat/completions",
            model: "custom-model",
            prompt: ""
        )

        let mockKeychain = MockKeychain()
        let suiteName = "TestDefaults-\(UUID().uuidString)"
        guard let mockDefaults = UserDefaults(suiteName: suiteName) else {
             throw NSError(domain: "VoiceInputTests", code: -1, userInfo: [NSLocalizedDescriptionKey: "Failed to create mock UserDefaults"])
        }
        mockDefaults.removePersistentDomain(forName: suiteName)
        
        let llmSettings = LLMSettingsViewModel(keychain: mockKeychain, userDefaults: mockDefaults)
        llmSettings.customProviders = [custom]
        llmSettings.selectedCustomProviderId = custom.id.uuidString
        llmSettings.llmPrompt = "built-in prompt"

        let withBuiltInPrompt = llmSettings.resolveEffectiveConfiguration()
        #expect(withBuiltInPrompt.prompt == "built-in prompt")

        llmSettings.llmPrompt = ""
        let withDefaultPrompt = llmSettings.resolveEffectiveConfiguration()
        #expect(withDefaultPrompt.prompt == LLMSettingsViewModel.defaultLLMPrompt)
    }

    @Test
    @MainActor
    func effectiveLLMConfig_customProviderWithNonEmptyPromptUsesCustomPrompt() async throws {
        let custom = CustomLLMProvider(
            name: "CustomWithPrompt",
            url: "https://custom.example.com/v1/chat/completions",
            model: "custom-model",
            prompt: "專屬自訂提示詞"
        )

        let mockKeychain = MockKeychain()
        let suiteName = "TestDefaults-\(UUID().uuidString)"
        guard let mockDefaults = UserDefaults(suiteName: suiteName) else {
             throw NSError(domain: "VoiceInputTests", code: -1, userInfo: [NSLocalizedDescriptionKey: "Failed to create mock UserDefaults"])
        }
        mockDefaults.removePersistentDomain(forName: suiteName)

        let llmSettings = LLMSettingsViewModel(keychain: mockKeychain, userDefaults: mockDefaults)
        llmSettings.customProviders = [custom]
        llmSettings.selectedCustomProviderId = custom.id.uuidString
        llmSettings.llmPrompt = "全域提示詞"

        let config = llmSettings.resolveEffectiveConfiguration()
        #expect(config.prompt == "專屬自訂提示詞")

        // 風格補充與詞彙應附加在 Custom Provider 提示詞之後
        let withStyle = llmSettings.resolveEffectiveConfiguration(targetBundleID: "com.apple.mail", vocabulary: ["VoiceInput"])
        #expect(withStyle.prompt == LLMPromptBuilder.buildSystemPrompt(base: "專屬自訂提示詞", style: .email, vocabulary: ["VoiceInput"]))
    }

    @Test
    @MainActor
    func effectiveLLMConfig_contextAwareToggleControlsStyle() async throws {
        let suiteName = "TestDefaults-\(UUID().uuidString)"
        guard let mockDefaults = UserDefaults(suiteName: suiteName) else {
             throw NSError(domain: "VoiceInputTests", code: -1, userInfo: [NSLocalizedDescriptionKey: "Failed to create mock UserDefaults"])
        }
        mockDefaults.removePersistentDomain(forName: suiteName)

        let llmSettings = LLMSettingsViewModel(keychain: MockKeychain(), userDefaults: mockDefaults)
        llmSettings.llmPrompt = "BASE"

        #expect(llmSettings.llmContextAwareEnabled)
        let enabled = llmSettings.resolveEffectiveConfiguration(targetBundleID: "com.tinyspeck.slackmacgap")
        #expect(enabled.prompt == LLMPromptBuilder.buildSystemPrompt(base: "BASE", style: .chat, vocabulary: []))

        llmSettings.llmContextAwareEnabled = false
        let disabled = llmSettings.resolveEffectiveConfiguration(targetBundleID: "com.tinyspeck.slackmacgap")
        #expect(disabled.prompt == "BASE")
    }

    // MARK: - T6-1 Trigger Mode 狀態機測試（Press-and-Hold）

    @Test
    @MainActor
    func pressAndHold_pressedWhenIdle_emitsStart() async throws {
        let controller = HotkeyInteractionController(mode: .pressAndHold)
        var startCount = 0
        var stopCount = 0
        controller.onStartRecording = { startCount += 1 }
        controller.onStopAndTranscribe = { stopCount += 1 }

        controller.isRecording = false
        controller.hotkeyPressed()

        #expect(startCount == 1)
        #expect(stopCount == 0)
    }

    @Test
    @MainActor
    func pressAndHold_releasedWhenRecording_emitsStop() async throws {
        let controller = HotkeyInteractionController(mode: .pressAndHold)
        var startCount = 0
        var stopCount = 0
        controller.onStartRecording = { startCount += 1 }
        controller.onStopAndTranscribe = { stopCount += 1 }

        controller.isRecording = true
        controller.hotkeyReleased()

        #expect(startCount == 0)
        #expect(stopCount == 1)
    }

    @Test
    @MainActor
    func pressAndHold_releasedWhenIdle_doesNothing() async throws {
        let controller = HotkeyInteractionController(mode: .pressAndHold)
        var startCount = 0
        var stopCount = 0
        controller.onStartRecording = { startCount += 1 }
        controller.onStopAndTranscribe = { stopCount += 1 }

        controller.isRecording = false
        controller.hotkeyReleased()

        #expect(startCount == 0)
        #expect(stopCount == 0)
    }

    // MARK: - T6-1 Trigger Mode 狀態機測試（Toggle）

    @Test
    @MainActor
    func toggle_pressedWhenIdle_emitsStart() async throws {
        let controller = HotkeyInteractionController(mode: .toggle)
        var startCount = 0
        var stopCount = 0
        controller.onStartRecording = { startCount += 1 }
        controller.onStopAndTranscribe = { stopCount += 1 }

        controller.isRecording = false
        controller.hotkeyPressed()

        #expect(startCount == 1)
        #expect(stopCount == 0)
    }

    @Test
    @MainActor
    func toggle_pressedWhenRecording_emitsStop() async throws {
        let controller = HotkeyInteractionController(mode: .toggle)
        var startCount = 0
        var stopCount = 0
        controller.onStartRecording = { startCount += 1 }
        controller.onStopAndTranscribe = { stopCount += 1 }

        controller.isRecording = true
        controller.hotkeyPressed()

        #expect(startCount == 0)
        #expect(stopCount == 1)
    }

    @Test
    @MainActor
    func toggle_released_doesNothing() async throws {
        let controller = HotkeyInteractionController(mode: .toggle)
        var startCount = 0
        var stopCount = 0
        controller.onStartRecording = { startCount += 1 }
        controller.onStopAndTranscribe = { stopCount += 1 }

        controller.hotkeyReleased()

        #expect(startCount == 0)
        #expect(stopCount == 0)
    }

    // MARK: - ViewModel Mock 依賴注入測試

    @Test
    @MainActor
    func viewModel_startRecording_capturesFrontmostApp() async throws {
        let suiteName = "TestDefaults-\(UUID().uuidString)"
        guard let mockDefaults = UserDefaults(suiteName: suiteName) else {
             throw NSError(domain: "VoiceInputTests", code: -1, userInfo: [NSLocalizedDescriptionKey: "Failed to create mock UserDefaults"])
        }
        mockDefaults.removePersistentDomain(forName: suiteName)
        let mockFrontmost = MockFrontmostAppProvider(bundleID: "com.apple.mail")

        let viewModel = VoiceInputViewModel(
            hotkeyManager: MockHotkeyManager(),
            audioEngine: MockAudioEngine(),
            inputSimulator: MockInputSimulator(),
            userDefaults: mockDefaults,
            clock: TestClock(),
            frontmostAppProvider: mockFrontmost
        )

        #expect(mockFrontmost.callCount == 0)
        viewModel.toggleRecording()
        #expect(viewModel.appState == .recording)
        #expect(mockFrontmost.callCount == 1)
    }

    @Test
    @MainActor
    func viewModel_toggleRecording_changesStateAndCallsAudioEngine() async throws {
        // Arrange
        let mockHotkey = MockHotkeyManager()
        let mockAudio = MockAudioEngine()
        let mockInput = MockInputSimulator()
        let suiteName = "TestDefaults-\(UUID().uuidString)"
        guard let mockDefaults = UserDefaults(suiteName: suiteName) else {
             throw NSError(domain: "VoiceInputTests", code: -1, userInfo: [NSLocalizedDescriptionKey: "Failed to create mock UserDefaults"])
        }
        mockDefaults.removePersistentDomain(forName: suiteName)

        // C1.2:注入 TestClock 跳過 stopRecordingAndTranscribe 內的 0.5s 等待
        let testClock = TestClock()

        let viewModel = VoiceInputViewModel(
            hotkeyManager: mockHotkey,
            audioEngine: mockAudio,
            inputSimulator: mockInput,
            userDefaults: mockDefaults,
            clock: testClock
        )

        #expect(viewModel.appState == .idle)
        #expect(mockAudio.isRecording == false)

        // Act: Start recording
        viewModel.toggleRecording()

        // 狀態變化是同步的(handleStartRecordingRequest → startRecording → appState = .recording)
        // MockAudioEngine.startRecording 內 isRecording = true 也是同步
        #expect(viewModel.appState == .recording)
        #expect(mockAudio.isRecording == true)

        // C1.2:等待 300ms debounce 過期(recordingStartTime 使用真實 Date,無法用 TestClock 跳過)
        try await Task.sleep(for: .milliseconds(400))

        // Act: Stop recording
        viewModel.toggleRecording()

        // C1.2:同步斷言 appState = .transcribing(stopRecordingAndTranscribe 內同步設定)
        #expect(viewModel.appState == .transcribing)
        #expect(mockAudio.isRecording == false)
    }

    /// 建立使用 mock 依賴的 ViewModel(快捷鍵流程測試用)
    @MainActor
    private func makeHotkeyFlowViewModel(
        hotkey: MockHotkeyManager,
        audio: MockAudioEngine
    ) throws -> VoiceInputViewModel {
        let suiteName = "TestDefaults-\(UUID().uuidString)"
        guard let mockDefaults = UserDefaults(suiteName: suiteName) else {
             throw NSError(domain: "VoiceInputTests", code: -1, userInfo: [NSLocalizedDescriptionKey: "Failed to create mock UserDefaults"])
        }
        mockDefaults.removePersistentDomain(forName: suiteName)
        let viewModel = VoiceInputViewModel(
            hotkeyManager: hotkey,
            audioEngine: audio,
            inputSimulator: MockInputSimulator(),
            userDefaults: mockDefaults,
            clock: TestClock()
        )
        viewModel.transcriptionManager.serviceFactory = { _, _, _ in MockTranscriptionService() }
        return viewModel
    }

    /// 錄音啟動失敗後,快捷鍵仍能再次開始錄音(不得卡在錄音中狀態)
    @Test
    @MainActor
    func viewModel_startRecordingFailure_hotkeyStillWorks() async throws {
        let mockHotkey = MockHotkeyManager()
        let mockAudio = MockAudioEngine()
        mockAudio.startRecordingShouldThrow = true
        let viewModel = try makeHotkeyFlowViewModel(hotkey: mockHotkey, audio: mockAudio)

        mockHotkey.simulatePress()
        await waitUntil { mockAudio.startRecordingCallback == nil && viewModel.appState == .idle }
        mockHotkey.simulateRelease()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(viewModel.appState == .idle)

        // 錄音裝置恢復後,下一次按下應能正常開始錄音
        mockAudio.startRecordingShouldThrow = false
        mockHotkey.simulatePress()
        await waitUntil { viewModel.appState == .recording }
        #expect(viewModel.appState == .recording)
        #expect(mockAudio.isRecording == true)
    }

    /// 極短按壓(< 300ms)應取消錄音,而不是繼續錄音
    @Test
    @MainActor
    func viewModel_shortPress_cancelsRecording() async throws {
        let mockHotkey = MockHotkeyManager()
        let mockAudio = MockAudioEngine()
        let viewModel = try makeHotkeyFlowViewModel(hotkey: mockHotkey, audio: mockAudio)
        let service = MockTranscriptionService()
        viewModel.transcriptionManager.serviceFactory = { _, _, _ in service }

        mockHotkey.simulatePress()
        await waitUntil { viewModel.appState == .recording }
        #expect(viewModel.appState == .recording)

        mockHotkey.simulateRelease()
        await waitUntil { viewModel.appState == .idle }
        #expect(viewModel.appState == .idle)
        #expect(mockAudio.isRecording == false)
        // 應取消而非停止,否則 Whisper 會多跑一次最終轉寫
        #expect(service.cancelCallCount == 1)
        #expect(service.stopCallCount == 0)
    }

    /// 建立使用 mock 轉錄服務的 ViewModel,並完成一次「開始 → 停止」錄音
    @MainActor
    private func makeViewModelAndStopRecording(
        service: MockTranscriptionService,
        clock: Clock,
        inputSimulator: MockInputSimulator? = nil,
        hotkey: MockHotkeyManager? = nil,
        llmNetwork: NetworkProviderProtocol? = nil,
        historyManager: HistoryManager? = nil,
        llmMinimumLength: Int = 0
    ) async throws -> VoiceInputViewModel {
        let suiteName = "TestDefaults-\(UUID().uuidString)"
        guard let mockDefaults = UserDefaults(suiteName: suiteName) else {
             throw NSError(domain: "VoiceInputTests", code: -1, userInfo: [NSLocalizedDescriptionKey: "Failed to create mock UserDefaults"])
        }
        mockDefaults.removePersistentDomain(forName: suiteName)

        let llmSettings = LLMSettingsViewModel(keychain: MockKeychain(), userDefaults: mockDefaults)
        if llmNetwork != nil {
            llmSettings.llmProvider = LLMProvider.ollama.rawValue
            llmSettings.llmEnabled = true
            llmSettings.llmMinimumLength = llmMinimumLength
        }

        let viewModel = VoiceInputViewModel(
            hotkeyManager: hotkey ?? MockHotkeyManager(),
            audioEngine: MockAudioEngine(),
            inputSimulator: inputSimulator ?? MockInputSimulator(),
            // 隔離使用者真實的歷史紀錄與 LLM 設定,避免測試寫入檔案或呼叫真實 API
            historyManager: historyManager ?? HistoryManager(fileSystem: MockFileSystem()),
            llmSettingsViewModel: llmSettings,
            llmService: LLMService(networkProvider: llmNetwork ?? MockNetworkProvider()),
            userDefaults: mockDefaults,
            clock: clock
        )
        let permissionManager = PermissionManager()
        permissionManager.checkAccessibilityOverride = { true }
        viewModel.permissionManager = permissionManager
        viewModel.transcriptionManager.serviceFactory = { _, _, _ in service }

        viewModel.toggleRecording()
        // 等待 300ms debounce 過期(recordingStartTime 使用真實 Date,無法用 TestClock 跳過)
        try await Task.sleep(for: .milliseconds(400))
        viewModel.toggleRecording()
        return viewModel
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool, timeout: TimeInterval = 1.0) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test
    @MainActor
    func viewModel_stopRecording_waitsForFinalTranscription() async throws {
        let service = MockTranscriptionService()
        service.completesStopImmediately = false
        let viewModel = try await makeViewModelAndStopRecording(service: service, clock: TimeoutHoldingClock())

        // 最終結果未回來前,維持轉寫狀態(舊版固定 0.5 秒後就結束)
        try await Task.sleep(for: .milliseconds(200))
        #expect(viewModel.appState == .transcribing)

        service.completeStop()
        await waitUntil { viewModel.appState == .idle }
        #expect(viewModel.appState == .idle)
    }

    @Test
    @MainActor
    func viewModel_stopRecording_finishesAfterTimeoutWithoutFinalResult() async throws {
        let service = MockTranscriptionService()
        service.completesStopImmediately = false
        // TestClock 立即返回,等同逾時
        let viewModel = try await makeViewModelAndStopRecording(service: service, clock: TestClock())

        await waitUntil { viewModel.appState == .idle }
        #expect(viewModel.appState == .idle)
    }

    /// 插入後不必等視窗隱藏即可再次錄音,且新錄音不影響待插入文字與新視窗的內容
    @Test
    @MainActor
    func viewModel_canRecordAgainImmediatelyAfterInsert() async throws {
        let service = MockTranscriptionService()
        service.completesStopImmediately = false
        let clock = ManualClock()
        let input = MockInputSimulator()
        let viewModel = try await makeViewModelAndStopRecording(service: service, clock: clock, inputSimulator: input)

        service.simulateResult(.success("第一句"))
        service.completeStop()
        // 插入(0.1 秒)與視窗隱藏(1 秒)的延遲都尚未結束
        await waitUntil { viewModel.appState == .idle && clock.isWaiting(for: .seconds(TimeConstants.focusSwitchDelay)) }
        #expect(viewModel.appState == .idle)
        #expect(input.insertedText == nil)

        viewModel.toggleRecording()
        #expect(viewModel.appState == .recording)
        service.simulateResult(.success("第二句"))
        await waitUntil { viewModel.transcribedText == "第二句" }

        clock.releaseAll()
        await waitUntil { input.insertedText != nil }
        try await Task.sleep(for: .milliseconds(50))
        #expect(input.insertedText == "第一句")
        #expect(viewModel.appState == .recording)
        #expect(viewModel.transcribedText == "第二句")
    }

    /// LLM 修正中再按快捷鍵,應取消請求並插入原文,且不顯示錯誤
    @Test
    @MainActor
    func viewModel_hotkeyDuringEnhancing_insertsOriginalText() async throws {
        let service = MockTranscriptionService()
        service.completesStopImmediately = false
        let hotkey = MockHotkeyManager()
        let input = MockInputSimulator()
        let clock = ManualClock()
        let viewModel = try await makeViewModelAndStopRecording(
            service: service, clock: clock, inputSimulator: input,
            hotkey: hotkey, llmNetwork: HangingNetworkProvider()
        )

        service.simulateResult(.success("原文"))
        service.completeStop()
        await waitUntil { viewModel.appState == .enhancing }
        #expect(viewModel.appState == .enhancing)

        hotkey.simulatePress()
        await waitUntil { viewModel.appState == .idle && clock.isWaiting(for: .seconds(TimeConstants.focusSwitchDelay)) }
        #expect(viewModel.appState == .idle)
        #expect(viewModel.lastLLMError == nil)

        clock.releaseAll()
        await waitUntil { input.insertedText != nil }
        #expect(input.insertedText == "原文")
    }

    /// LLM 修正後,歷史紀錄應同時保存最終文字與原文
    @Test
    @MainActor
    func viewModel_llmCorrection_keepsRawTextInHistory() async throws {
        let service = MockTranscriptionService()
        service.completesStopImmediately = false
        let network = MockNetworkProvider()
        network.mockData = Data(#"{"message":{"role":"assistant","content":"修正後"},"done":true}"#.utf8)
        let history = HistoryManager(fileSystem: MockFileSystem())
        let viewModel = try await makeViewModelAndStopRecording(
            service: service, clock: ManualClock(), llmNetwork: network, historyManager: history
        )

        service.simulateResult(.success("修正前"))
        service.completeStop()
        await waitUntil { !history.transcriptionHistory.isEmpty }

        #expect(viewModel.lastLLMError == nil)
        #expect(history.transcriptionHistory.first?.text == "修正後")
        #expect(history.transcriptionHistory.first?.rawText == "修正前")
    }

    /// 少於門檻的短句不送 LLM,達到門檻才送
    @Test(arguments: [("一二三四", 0), ("一二三四五", 1)])
    @MainActor
    func viewModel_shortText_skipsLLM(text: String, expectedRequests: Int) async throws {
        let service = MockTranscriptionService()
        service.completesStopImmediately = false
        let network = MockNetworkProvider()
        network.mockData = Data(#"{"message":{"role":"assistant","content":"修正後"},"done":true}"#.utf8)
        let history = HistoryManager(fileSystem: MockFileSystem())
        let viewModel = try await makeViewModelAndStopRecording(
            service: service, clock: ManualClock(), llmNetwork: network,
            historyManager: history, llmMinimumLength: 5
        )

        service.simulateResult(.success(text))
        service.completeStop()
        await waitUntil { !history.transcriptionHistory.isEmpty }

        #expect(viewModel.lastLLMError == nil)
        #expect(network.requestsReceived.count == expectedRequests)
        #expect(history.transcriptionHistory.first?.text == (expectedRequests == 0 ? text : "修正後"))
    }

    /// 選擇模型後立即預載,但錄音中不可更換服務
    @Test
    @MainActor
    func viewModel_selectModel_preloadsOnlyWhenIdle() throws {
        let suiteName = "TestDefaults-\(UUID().uuidString)"
        let mockDefaults = try #require(UserDefaults(suiteName: suiteName))
        mockDefaults.set(SpeechRecognitionEngine.whisper.rawValue, forKey: "selectedSpeechEngine")
        let modelManager = ModelManager(userDefaults: mockDefaults, fileSystem: MockFileSystem())
        let viewModel = VoiceInputViewModel(
            hotkeyManager: MockHotkeyManager(),
            audioEngine: MockAudioEngine(),
            inputSimulator: MockInputSimulator(),
            historyManager: HistoryManager(fileSystem: MockFileSystem()),
            llmSettingsViewModel: LLMSettingsViewModel(keychain: MockKeychain(), userDefaults: mockDefaults),
            modelManager: modelManager,
            userDefaults: mockDefaults,
            clock: TestClock()
        )
        var createdModels: [String] = []
        viewModel.transcriptionManager.serviceFactory = { _, url, _ in
            createdModels.append(url?.lastPathComponent ?? "")
            return MockTranscriptionService()
        }

        modelManager.selectModel(ImportedModel(name: "a", fileName: "a.bin"))
        #expect(createdModels == ["a.bin"])

        viewModel.toggleRecording()
        #expect(viewModel.appState == .recording)
        modelManager.selectModel(ImportedModel(name: "b", fileName: "b.bin"))
        #expect(createdModels == ["a.bin"])
    }

    // MARK: - API Key 切換測試

    @Test
    @MainActor
    func llmSettings_switchProvider_loadsCorrectAPIKey() async throws {
        // Arrange
        let mockKeychain = MockKeychain()
        let suiteName = "TestDefaults-\(UUID().uuidString)"
        guard let mockDefaults = UserDefaults(suiteName: suiteName) else {
             throw NSError(domain: "VoiceInputTests", code: -1, userInfo: [NSLocalizedDescriptionKey: "Failed to create mock UserDefaults"])
        }
        mockDefaults.removePersistentDomain(forName: suiteName)
        
        // 預先在 Keychain 中存入兩個不同的 API Key
        mockKeychain.save("openai-secret-key", service: "com.tenyi.voiceinput", account: "llmAPIKey.OpenAI")
        mockKeychain.save("anthropic-secret-key", service: "com.tenyi.voiceinput", account: "llmAPIKey.Anthropic")
        
        let llmSettings = LLMSettingsViewModel(keychain: mockKeychain, userDefaults: mockDefaults)
        
        // Act & Assert 1: 初始化或切換到 OpenAI
        llmSettings.llmProvider = LLMProvider.openAI.rawValue
        llmSettings.loadAPIKey(for: .openAI) // 模擬 View 出現或 Provider 變更時觸發的載入
        #expect(llmSettings.llmAPIKey == "openai-secret-key")
        
        // Act & Assert 2: 切換到 Anthropic
        llmSettings.llmProvider = LLMProvider.anthropic.rawValue
        llmSettings.loadAPIKey(for: .anthropic)
        #expect(llmSettings.llmAPIKey == "anthropic-secret-key")
    }
}
import Foundation
@testable import VoiceInput

class MockKeychain: KeychainProtocol {
    private var storage: [String: String] = [:]
    
    func save(_ value: String, service: String, account: String) {
        let key = "\(service)-\(account)"
        storage[key] = value
    }
    
    func read(service: String, account: String) -> String? {
        let key = "\(service)-\(account)"
        return storage[key]
    }
    
    func delete(service: String, account: String) {
        let key = "\(service)-\(account)"
        storage.removeValue(forKey: key)
    }
}

/// 逾時等級(>= 10 秒)的 sleep 會一直等待,其餘立即返回
private struct TimeoutHoldingClock: Clock {
    func sleep(for duration: Duration) async {
        guard duration >= .seconds(10) else { return }
        try? await Task.sleep(for: .seconds(3600))
    }
}

/// 請求永不回應,直到 Task 被取消
private struct HangingNetworkProvider: NetworkProviderProtocol {
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await Task.sleep(for: .seconds(3600))
        throw URLError(.timedOut)
    }
}

/// sleep 會一直等待,直到測試呼叫 releaseAll()
@MainActor
private final class ManualClock: Clock {
    private var waiters: [(duration: Duration, continuation: CheckedContinuation<Void, Never>)] = []

    func sleep(for duration: Duration) async {
        await withCheckedContinuation { waiters.append((duration, $0)) }
    }

    func isWaiting(for duration: Duration) -> Bool {
        waiters.contains { $0.duration == duration }
    }

    func releaseAll() {
        let released = waiters
        waiters = []
        released.forEach { $0.continuation.resume() }
    }
}
