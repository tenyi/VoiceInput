import Foundation
import SwiftUI
import Combine
import AVFoundation
import AppKit
import os
import UniformTypeIdentifiers

/// 應用程式狀態
enum AppState {
    case idle       // 待機中
    case recording  // 錄音中（按住 hotkey）
    case transcribing // 轉寫中
    case enhancing  // LLM 增強中
}

/// 應用程式狀態訊息常數
enum AppStatusMessage {
    static var waitingForInput: String { NSLocalizedString("status.waitingForInput", value: "等待輸入...", comment: "") }
    static var listening: String { NSLocalizedString("status.listening", value: "聆聽中...", comment: "") }
    static var transcribing: String { NSLocalizedString("status.transcribing", value: "轉寫中...", comment: "") }
    static var enhancing: String { NSLocalizedString("status.enhancing", value: "增強中...", comment: "") }
    static var recognitionErrorPrefix: String { NSLocalizedString("status.recognitionErrorPrefix", value: "識別錯誤：", comment: "") }
    static var missingWhisperModel: String { NSLocalizedString("status.missingWhisperModel", value: "請先在設定中選擇有效的 本機模型檔案", comment: "") }
    static var recordingFailedPrefix: String { NSLocalizedString("status.recordingFailedPrefix", value: "錄音啟動失敗：", comment: "") }
    static var llmCorrectionFailed: String { NSLocalizedString("status.llmCorrectionFailed", value: "LLM 修正失敗", comment: "") }
}

// MARK: - 時間常量

/// 時間間隔常數（秒）
enum TimeConstants {
    /// 防抖間距：錄音時間少於此值視為誤觸並取消錄音
    static let debounceInterval: Double = 0.3
    /// 浮動視窗隱藏延遲：顯示最終結果後等待此時間才隱藏
    static let windowHideDelay: Double = 1.0
    /// 錯誤訊息顯示時間
    static let errorDisplayDelay: Double = 2.0
    /// 焦點切換延遲：確保目標應用程式取得焦點
    static let focusSwitchDelay: Double = 0.1
    /// 等待最終辨識結果的上限：逾時則以目前已有的文字繼續
    static let finalTranscriptionTimeout: Double = 15.0
}

/// 負責管理 VoiceInput 應用程式狀態的 ViewModel
@MainActor
class VoiceInputViewModel: ObservableObject {
    nonisolated private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "VoiceInput", category: "VoiceInputViewModel")

    // MARK: - 持久化設定 (Refactored from AppStorage for DI support)
    @Published var selectedLanguage: String {
        didSet {
            userDefaults.set(selectedLanguage, forKey: "selectedLanguage")
            preloadWhisperModelIfNeeded()
        }
    }
    @Published var autoInsertText: Bool {
        didSet { userDefaults.set(autoInsertText, forKey: "autoInsertText") }
    }

    /// 是否將中文結果的半形標點轉為全形
    @Published var useFullwidthPunctuation: Bool {
        didSet { userDefaults.set(useFullwidthPunctuation, forKey: "useFullwidthPunctuation") }
    }
    @Published var selectedHotkey: String {
        didSet { userDefaults.set(selectedHotkey, forKey: "selectedHotkey") }
    }
    /// T4-1：錄音觸發模式（按住說話 / 單鍵切換）
    @Published var recordingTriggerMode: String {
        didSet { userDefaults.set(recordingTriggerMode, forKey: "recordingTriggerMode") }
    }
    @Published var selectedSpeechEngine: String {
        didSet {
            userDefaults.set(selectedSpeechEngine, forKey: "selectedSpeechEngine")
            preloadWhisperModelIfNeeded()
        }
    }
    @Published private var selectedInputDeviceStorage: String {
        didSet { userDefaults.set(selectedInputDeviceStorage, forKey: "selectedInputDeviceID") }
    }
    
    private let userDefaults: UserDefaults

    /// M-5 修復:歷史管理器透過注入,測試時可替換
    private let historyManager: HistoryManager

    /// A2.1:LLM 設定透過注入,測試時可替換為 mock
    private let llmSettingsViewModel: LLMSettingsViewModel

    /// LLM 服務透過注入,測試時可替換網路層
    private let llmService: LLMService

    /// A2.2:模型管理器透過注入,測試時可替換為 mock
    private let modelManager: ModelManager

    /// A1.2:時鐘抽象;測試可注入 TestClock 跳過延遲,生產環境使用 SystemClock
    let clock: Clock

    // MARK: - Speech Engine 選項

    // MARK: - 運行時狀態
    /// 當前應用程式狀態
    @Published var appState: AppState = .idle

    /// 是否正在錄音
    var isRecording: Bool { appState == .recording }
    /// 是否正在轉寫
    var isTranscribing: Bool { appState == .transcribing }

    /// 已轉錄的文字內容
    @Published var transcribedText = AppStatusMessage.waitingForInput
    
    /// LLM 修正錯誤訊息（用於在懸浮視窗顯示）
    @Published var lastLLMError: String?
    /// 權限狀態
    @Published var permissionGranted = false
    /// 錄音開始時間（用於防抖，避免極短暫的錄音）
    private var recordingStartTime: Date?

    /// 音訊引擎 (依賴注入)
    private var audioEngine: AudioEngineProtocol

    /// 可用的音訊輸入設備列表
    var availableInputDevices: [AudioInputDevice] {
        audioEngine.availableInputDevices
    }

    /// 當前選擇的音訊輸入設備 ID
    @Published var selectedInputDeviceID: String? {
        didSet {
            audioEngine.selectedDeviceID = selectedInputDeviceID
            selectedInputDeviceStorage = selectedInputDeviceID ?? ""
        }
    }

    /// 刷新音訊設備列表
    func refreshAudioDevices() {
        audioEngine.refreshAvailableDevices()
        Task { @MainActor [weak self] in
            self?.reconcileSelectedInputDevice()
        }
    }
    /// T4-2：快捷鍵互動策略層，負責將按鍵事件轉換為開始/停止語意
    private var hotkeyController: HotkeyInteractionController = HotkeyInteractionController()
    
    /// 快捷鍵管理器 (依賴注入)
    private var hotkeyManager: HotkeyManagerProtocol

    /// 轉錄管理器 - 負責轉錄狀態管理
    // 注意：不使用 @ObservedObject，因為該 wrapper 只在 SwiftUI View 中有效。
    // 子物件的 objectWillChange 透過 Combine 在 setupTranscriptionManager() 中手動橋接。
    var transcriptionManager = TranscriptionManager()
    
    /// Combine 訂閱
    private var cancellables = Set<AnyCancellable>()
    /// 輸入模擬器 (依賴注入)
    private var inputSimulator: InputSimulatorProtocol

    /// 前景 App 提供者 (依賴注入)
    private let frontmostAppProvider: FrontmostAppProviding

    /// 錄音開始時的前景 App bundle ID,用於 LLM 風格補充
    private var recordingTargetBundleID: String?

    /// 目前等待中的轉寫結束識別碼;完成回呼與逾時只有先到者生效
    private var pendingFinishID: UUID?

    /// 等待中的浮動視窗隱藏工作
    private var windowHideTask: Task<Void, Never>?

    /// 進行中的 LLM 修正；取消後改用原文
    private var llmCorrectionTask: Task<Void, Never>?

    /// 權限管理員
    // 注意：不使用 @ObservedObject，因為該 wrapper 只在 SwiftUI View 中有效。
    // 子物件的 objectWillChange 透過 Combine 在 setupTranscriptionManager() 中手動橋接。
    var permissionManager = PermissionManager.shared

    /// 可選語言清單
    let availableLanguages = [
        "zh-TW": "繁體中文 (Taiwan)",
        "zh-CN": "簡體中文 (China)",
        "en-US": "English (US)",
        "ja-JP": "日本語 (Japan)"
    ]

    /// 取得目前的語音辨識引擎
    var currentSpeechEngine: SpeechRecognitionEngine {
        SpeechRecognitionEngine(rawValue: selectedSpeechEngine) ?? .apple
    }

    init(
        hotkeyManager: HotkeyManagerProtocol,
        audioEngine: AudioEngineProtocol,
        inputSimulator: InputSimulatorProtocol,
        historyManager: HistoryManager? = nil,
        llmSettingsViewModel: LLMSettingsViewModel? = nil,
        llmService: LLMService? = nil,
        modelManager: ModelManager? = nil,
        userDefaults: UserDefaults = .standard,
        clock: Clock = SystemClock(),
        frontmostAppProvider: FrontmostAppProviding? = nil
    ) {
        self.hotkeyManager = hotkeyManager
        self.audioEngine = audioEngine
        self.inputSimulator = inputSimulator
        self.historyManager = historyManager ?? AppDelegate.sharedHistoryManager
        self.llmSettingsViewModel = llmSettingsViewModel ?? AppDelegate.sharedLLMSettingsViewModel
        self.llmService = llmService ?? LLMService.shared
        self.modelManager = modelManager ?? AppDelegate.sharedModelManager
        self.userDefaults = userDefaults
        self.clock = clock
        self.frontmostAppProvider = frontmostAppProvider ?? WorkspaceFrontmostAppProvider()
        
        // Initialize properties from UserDefaults
        self.selectedLanguage = userDefaults.string(forKey: "selectedLanguage") ?? "zh-TW"
        self.autoInsertText = userDefaults.object(forKey: "autoInsertText") != nil ? userDefaults.bool(forKey: "autoInsertText") : true
        self.useFullwidthPunctuation = userDefaults.object(forKey: "useFullwidthPunctuation") as? Bool ?? true
        self.selectedHotkey = userDefaults.string(forKey: "selectedHotkey") ?? HotkeyOption.rightCommand.rawValue
        self.recordingTriggerMode = userDefaults.string(forKey: "recordingTriggerMode") ?? RecordingTriggerMode.pressAndHold.rawValue
        self.selectedSpeechEngine = userDefaults.string(forKey: "selectedSpeechEngine") ?? SpeechRecognitionEngine.apple.rawValue
        self.selectedInputDeviceStorage = userDefaults.string(forKey: "selectedInputDeviceID") ?? ""
        
        // Initialize runtime properties
        self.selectedInputDeviceID = selectedInputDeviceStorage.isEmpty ? nil : selectedInputDeviceStorage
        self.audioEngine.selectedDeviceID = self.selectedInputDeviceID

        setupAudioEngine()
        setupHotkeys()
        refreshAudioDevices()
        setupTranscriptionManager()
        setupDeviceObservers()
        self.modelManager.modelSelected
            .sink { [weak self] in self?.preloadWhisperModelIfNeeded() }
            .store(in: &cancellables)
        preloadWhisperModelIfNeeded()
    }

    /// 裝置插拔時重新整理清單並校正選擇，讓 UI 與 AudioEngine 保持一致
    private func setupDeviceObservers() {
        let center = NotificationCenter.default
        center.publisher(for: AVCaptureDevice.wasConnectedNotification)
            .merge(with: center.publisher(for: AVCaptureDevice.wasDisconnectedNotification))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshAudioDevices() }
            .store(in: &cancellables)
    }

    @MainActor
    convenience init() {
        self.init(
            hotkeyManager: HotkeyManager.shared,
            audioEngine: AudioEngine.shared,
            inputSimulator: InputSimulator.shared
        )
    }
    
    /// 辨識與 LLM 修正結果共用的後處理：簡轉繁、全形標點、字典替換
    private func postProcess(_ text: String) -> String {
        var processedText = text
        if selectedLanguage == "zh-TW" {
            processedText = processedText.toTraditionalChinese()
        }
        if useFullwidthPunctuation && selectedLanguage.hasPrefix("zh") {
            processedText = processedText.convertingToFullwidthPunctuation()
        }
        // 字典最後執行，使用者的替換規則優先
        return DictionaryManager.shared.replaceText(processedText)
    }

    private func setupTranscriptionManager() {
        transcriptionManager.textProcessor = { [weak self] text in
            self?.postProcess(text) ?? text
        }
        
        // 將 transcriptionManager 的 text 同步到 ViewModel 供 UI 綁定
        transcriptionManager.$transcribedText
            .receive(on: RunLoop.main)
            .sink { [weak self] newText in
                self?.transcribedText = newText
            }
            .store(in: &cancellables)
        
        // 橋接子 ObservableObject 的 objectWillChange 到父 ViewModel，
        // 確保 SwiftUI 觀察到子物件狀態變更時能正確觸發 View 更新。
        // （@ObservedObject 只在 SwiftUI View 中有效，class 內需手動橋接）
        transcriptionManager.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        permissionManager.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }


    /// 設定音訊引擎與檢查權限
    private func setupAudioEngine() {
        if ProcessInfo.processInfo.isRunningForPreview {
            return
        }
        // 檢查所有權限狀態
        permissionManager.checkAllPermissions()

        // 請求必要的權限
        audioEngine.checkPermission { [weak self] granted in
            // H-9 修復:callback 不保證在主執行緒觸發,包裝為 @MainActor Task
            // 以安全存取 @Published 屬性 permissionGranted
            Task { @MainActor [weak self] in
                self?.permissionGranted = granted
            }
        }
    }

    /// 校正已選擇的輸入設備：
    /// 若設備仍存在則保留，若不存在則回退到系統預設。
    private func reconcileSelectedInputDevice() {
        guard let selectedID = selectedInputDeviceID else { return }

        let exists = availableInputDevices.contains { $0.id == selectedID }
        if !exists {
            selectedInputDeviceID = nil
        }
    }

    /// 設定快捷鍵監聽（T4-3：將 HotkeyManager 事件接入 HotkeyInteractionController）
    private func setupHotkeys() {
        if ProcessInfo.processInfo.isRunningForPreview {
            return
        }
        // 套用儲存的快捷鍵設定
        if let savedHotkey = HotkeyOption(rawValue: selectedHotkey) {
            hotkeyManager.setHotkey(savedHotkey)
        }

        // 套用儲存的觸發模式設定
        let savedMode = RecordingTriggerMode(rawValue: recordingTriggerMode) ?? .pressAndHold
        hotkeyController.mode = savedMode

        // Controller 輸出回調接入 ViewModel 的主流程
        hotkeyController.onStartRecording = { [weak self] in
            self?.handleStartRecordingRequest()
        }
        hotkeyController.onStopAndTranscribe = { [weak self] in
            self?.handleStopRecordingRequest()
        }

        // HotkeyManager 原始按鍵事件 → 轉發給 Controller
        hotkeyManager.onHotkeyPressed = { [weak self] in
            Task { @MainActor [weak self] in
                self?.hotkeyController.hotkeyPressed()
            }
        }
        hotkeyManager.onHotkeyReleased = { [weak self] in
            Task { @MainActor [weak self] in
                self?.hotkeyController.hotkeyReleased()
            }
        }

        // H-8 修復:不在 init 內呼叫 startMonitoring(),
        // 改由 AppDelegate.applicationDidFinishLaunching 顯式啟動,
        // 避免 static let 初始化早於 applicationDidFinishLaunching 導致 CGEventTap 在 App 還沒準備好時啟動。
    }

    /// H-8 修復:由 AppDelegate.applicationDidFinishLaunching 呼叫,顯式啟動快捷鍵監聽。
    func startHotkeyMonitoring() {
        hotkeyManager.startMonitoring()
    }

    /// 更新快捷鍵設定
    /// - Parameter option: 新的快捷鍵選項
    func updateHotkey(_ option: HotkeyOption) {
        selectedHotkey = option.rawValue
        hotkeyManager.setHotkey(option)
    }

    /// T4-3：更新觸發模式（即時生效，不需重啟 App）
    func updateRecordingTriggerMode(_ mode: RecordingTriggerMode) {
        recordingTriggerMode = mode.rawValue
        hotkeyController.mode = mode
        logger.info("觸發模式已切換為: \(mode.rawValue)")
    }

    // MARK: - 快捷鍵處理

    /// Controller 回調：處理開始錄音請求
    private func handleStartRecordingRequest() {
        logger.info("[HotkeyFlow] 收到 start 請求，mode=\(self.recordingTriggerMode), appState=\(String(describing: self.appState))")
        // LLM 修正中再按一次快捷鍵：跳過修正，直接插入原文
        if appState == .enhancing {
            logger.info("[HotkeyFlow] 跳過 LLM 修正，改用原文")
            llmCorrectionTask?.cancel()
            return
        }

        // 如果不在閒置狀態，忽略
        guard appState == .idle else {
            logger.info("[HotkeyFlow] 忽略 start：非 idle，appState=\(String(describing: self.appState))")
            return
        }

        // 檢查權限
        guard audioEngine.permissionGranted else {
            // 透過 audioEngine 重新檢查，讓 AudioEngine 自身的 permissionGranted 一併更新
            audioEngine.checkPermission { [weak self] granted in
                // H-9 修復:completion 不保證在主執行緒,包裝為 @MainActor Task
                Task { @MainActor [weak self] in
                    if granted {
                        self?.startRecording()
                    }
                }
            }
            return
        }

        startRecording()
    }

    /// Controller 回調：處理停止錄音請求
    private func handleStopRecordingRequest() {
        logger.info("[HotkeyFlow] 收到 stop 請求，mode=\(self.recordingTriggerMode), appState=\(String(describing: self.appState))")
        // 只有在錄音狀態才處理
        guard appState == .recording else {
            logger.info("[HotkeyFlow] 忽略 stop：非 recording，appState=\(String(describing: self.appState))")
            return
        }

        // 防抖：錄音時間少於 300ms 視為誤觸，直接取消錄音
        if let startTime = recordingStartTime,
           Date().timeIntervalSince(startTime) < TimeConstants.debounceInterval {
            logger.warning("錄音時間過短（< 300ms），取消錄音")
            cancelRecording()
            return
        }

        stopRecordingAndTranscribe()
    }

    /// 取消錄音：停止擷取並丟棄結果，不進入轉寫流程
    private func cancelRecording() {
        audioEngine.stopRecording()
        hotkeyController.isRecording = false
        transcriptionManager.cancelTranscription()
        WindowManager.shared.hideFloatingWindow()
        appState = .idle
        transcribedText = AppStatusMessage.waitingForInput
    }

    /// 使用 Whisper 時預先在背景載入模型,避免第一次錄音才載入
    private func preloadWhisperModelIfNeeded() {
        // 錄音或轉寫中不可更換服務，否則會遺失進行中的內容；下次錄音時會重新配置
        guard appState == .idle,
              currentSpeechEngine == .whisper,
              let modelURL = modelManager.getSelectedModelURL() else { return }
        transcriptionManager.configure(engine: .whisper, modelURL: modelURL, language: selectedLanguage)
        transcriptionManager.preloadModel()
    }

    /// 開始錄音
    private func startRecording() {
        // 上一次的視窗可能仍在等待隱藏，避免關掉這次的視窗
        windowHideTask?.cancel()
        lastLLMError = nil

        // 確保 WindowManager 已有 viewModel 設定
        if WindowManager.shared.viewModel == nil {
            WindowManager.shared.viewModel = self
        }

        // 配置 TranscriptionManager
        switch currentSpeechEngine {
        case .apple:
            transcriptionManager.configure(engine: .apple, modelURL: nil, language: selectedLanguage)
        case .whisper:
            // 檢查模型路徑是否存在
            guard let modelURL = self.modelManager.getSelectedModelURL() else {
                 transcribedText = AppStatusMessage.missingWhisperModel
                 WindowManager.shared.showFloatingWindow(isRecording: true)
                 appState = .recording // 暫時進入狀態以顯示錯誤
                 
                 Task { @MainActor [weak self] in
                     await self?.clock.sleep(for: .seconds(2.0))
                     guard let self else { return }
                     WindowManager.shared.hideFloatingWindow()
                     self.appState = .idle
                     self.transcribedText = AppStatusMessage.waitingForInput
                 }
                 return
            }
            transcriptionManager.configure(engine: .whisper, modelURL: modelURL, language: selectedLanguage)
        }

        // 浮動視窗不搶焦點,此時的前景 App 即為輸入目標
        recordingTargetBundleID = frontmostAppProvider.frontmostBundleIdentifier()

        // 顯示浮動視窗（錄音模式）
        WindowManager.shared.showFloatingWindow(isRecording: true)

        transcribedText = ""
        transcriptionManager.startTranscription()

        // 記錄錄音開始時間（用於防抖）
        recordingStartTime = Date()

        appState = .recording

        do {
            try audioEngine.startRecording { [weak self] buffer in
                self?.transcriptionManager.processAudioBuffer(buffer)
            }
            // 錄音啟動成功後才通知 Controller，避免失敗時 Controller 停在錄音中狀態
            hotkeyController.isRecording = true
        } catch {
            // 錄音啟動失敗，恢復狀態
            transcriptionManager.stopTranscription()
            appState = .idle
            transcribedText = "\(AppStatusMessage.recordingFailedPrefix)\(error.localizedDescription)"
            // 延遲 2 秒後再隱藏視窗，讓使用者能看清錯誤
            scheduleWindowHide(after: TimeConstants.errorDisplayDelay)
        }
    }

    /// 停止錄音並開始轉寫
    private func stopRecordingAndTranscribe() {
        // 停止錄音
        logger.info("[HotkeyFlow] stopRecordingAndTranscribe：開始停止錄音與轉寫")
        audioEngine.stopRecording()
        // 通知 Controller 錄音已結束
        hotkeyController.isRecording = false

        // 切換到轉寫狀態
        appState = .transcribing

        // 顯示浮動視窗（轉寫模式）
        WindowManager.shared.showFloatingWindow(isRecording: false)

        // 等最終辨識結果回來再插入(Whisper 大模型可能需數秒),逾時則以現有文字繼續
        let finishID = UUID()
        pendingFinishID = finishID
        transcriptionManager.stopTranscription { [weak self] in
            self?.completeTranscribing(finishID)
        }
        Task { @MainActor [weak self] in
            await self?.clock.sleep(for: .seconds(TimeConstants.finalTranscriptionTimeout))
            self?.completeTranscribing(finishID)
        }
    }

    /// 最終結果到達或逾時後進入插入流程(只執行一次)
    private func completeTranscribing(_ finishID: UUID) {
        guard pendingFinishID == finishID else { return }
        pendingFinishID = nil
        // Combine sink 會延後一個 run loop 才同步,這裡直接取最新結果
        transcribedText = transcriptionManager.transcribedText
        finishTranscribing()
    }

    /// 完成轉寫，插入文字並隱藏視窗
    private func finishTranscribing() {
        // 檢查是否有有效文字（排除空字串和錯誤訊息）
        let hasValidText = !transcribedText.isEmpty &&
                          !transcribedText.hasPrefix(AppStatusMessage.recognitionErrorPrefix) &&
                          transcribedText != AppStatusMessage.waitingForInput

        // 有有效文字的情況
        if hasValidText {
            if self.llmSettingsViewModel.llmEnabled,
               transcribedText.count >= self.llmSettingsViewModel.llmMinimumLength {
                // 啟用 LLM 修正：設置為增強中狀態
                appState = .enhancing
                let rawText = transcribedText

                performLLMCorrection { [weak self] in
                    self?.appState = .transcribing
                    self?.proceedToInsertAndHide(rawText: rawText)
                }
            } else {
                // 未啟用 LLM 或屬於短句：直接插入文字並隱藏
                proceedToInsertAndHide()
            }
        } else {
            // 無有效文字，直接結束
            finishSession()
        }
    }

    /// 執行 LLM 文字修正
    private func performLLMCorrection(completion: @escaping () -> Void) {
        // 透過 AppDelegate 的靜態 sharedLLMSettingsViewModel 取得設定，
        // 避免在 ViewModel 中直接依賴 EnvironmentObject
        let config = self.llmSettingsViewModel.resolveEffectiveConfiguration(
            targetBundleID: recordingTargetBundleID,
            vocabulary: DictionaryManager.shared.vocabularyTerms()
        )

        llmCorrectionTask = Task {
            do {
                let correctedText = try await llmService.correctText(
                    text: transcribedText,
                    prompt: config.prompt,
                    provider: config.provider,
                    apiKey: config.apiKey,
                    url: config.url,
                    model: config.model,
                    apiFormat: config.apiFormat
                )
                
                await MainActor.run { [weak self] in
                    // 使用者已選擇跳過，保留原文
                    guard !Task.isCancelled else {
                        completion()
                        return
                    }

                    if let self {
                        self.transcribedText = self.postProcess(correctedText)
                    }
                    
                    completion()
                }
            } catch {
                await MainActor.run { [weak self] in
                    // 若修正失敗，保留原文繼續執行，並記錄錯誤訊息（使用者主動跳過不算錯誤）
                    if !Task.isCancelled {
                        self?.lastLLMError = error.localizedDescription
                        self?.logger.error("LLM 修正失敗: \(error.localizedDescription)")
                    }
                    
                    completion()
                }
            }
        }
    }

    /// 執行插入文字並隱藏視窗
    /// - Parameter rawText: LLM 修正前的原文，供歷史紀錄保存
    private func proceedToInsertAndHide(rawText: String? = nil) {
        // 先存下文字：回到待機後新的錄音會清空 transcribedText
        let text = transcribedText
        Task { @MainActor in
            historyManager.addHistoryIfNeeded(text, rawText: rawText)
        }

        // 自動插入文字到當前應用程式
        if autoInsertText && !text.isEmpty && text != AppStatusMessage.waitingForInput {
            // 檢查輔助功能權限
            // 注意：PermissionManager completion 不保證在主執行緒回呼，
            // 因此用 Task @MainActor 確保後續存取 @MainActor 屬性的安全性。
            permissionManager.requestPermissionIfNeeded(.accessibility) { [weak self] granted in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if granted {
                        self.insertText(text)
                    }
                    self.finishSession()
                }
            }
        } else {
            finishSession()
        }
    }

    /// 插入文字到當前焦點
    private func insertText(_ text: String) {
        // 延遲確保焦點切換
        Task { @MainActor [weak self] in
            await self?.clock.sleep(for: .seconds(TimeConstants.focusSwitchDelay))
            self?.inputSimulator.insertText(text)
        }
    }

    /// 結束本次流程：立即回到待機以接受下一次錄音，視窗則延後隱藏
    private func finishSession() {
        appState = .idle
        // 有 LLM 錯誤時多顯示一段時間
        let errorDelay = lastLLMError == nil ? 0 : TimeConstants.errorDisplayDelay
        scheduleWindowHide(after: errorDelay + TimeConstants.windowHideDelay)
    }

    /// 延遲後隱藏浮動視窗並清除顯示內容；開始新的錄音時會取消
    private func scheduleWindowHide(after seconds: Double) {
        windowHideTask?.cancel()
        windowHideTask = Task { @MainActor [weak self] in
            await self?.clock.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled else { return }
            WindowManager.shared.hideFloatingWindow()
            self.lastLLMError = nil
            self.transcribedText = AppStatusMessage.waitingForInput
        }
    }

    /// 切換錄音狀態 (開始/停止) - 保留作為按鈕使用
    func toggleRecording() {
        if isRecording {
            handleStopRecordingRequest()
        } else if appState == .idle {
            handleStartRecordingRequest()
        }
    }
}

// MARK: - 簡轉繁擴展
/// 使用 ICU 將簡體中文轉換為繁體中文
extension String {
    /// 將簡體中文轉換為繁體中文
    /// 使用 Core Foundation 的 CFStringTransform 實現
    func toTraditionalChinese() -> String {
        // 已是繁體的文字不轉換，避免誤改繁體也使用的字（如「干擾」變「乾擾」、「姓范」變「姓範」）
        // 以是否含有 CP950（Big5）以外的漢字判斷是否有簡體字
        let cp950 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.dosChineseTrad.rawValue)
        ))
        guard unicodeScalars.contains(where: {
            $0.properties.isIdeographic && !String($0).canBeConverted(to: cp950)
        }) else { return self }
        return convertingSimplifiedToTraditional()
    }

    /// 不檢查內容，直接將文字視為簡體並轉換為繁體
    nonisolated func convertingSimplifiedToTraditional() -> String {
        let input = NSMutableString(string: self)
        var range = CFRangeMake(0, input.length)
        // 使用 ICU Transform: Simplified Chinese to Traditional Chinese
        // 必須使用 "Hans-Hant"；只寫 "Hant" 會回傳成功但不轉換任何文字
        let transformName = "Hans-Hant" as CFString
        CFStringTransform(input, &range, transformName, false)
        // ICU 將「启」轉為異體字「啓」，改用台灣慣用的「啟」
        return (input as String).replacingOccurrences(of: "啓", with: "啟")
    }
}

// MARK: - 全形標點擴展
extension String {
    /// 將中文語句中的半形標點轉為全形，並移除標點旁多餘的空格
    ///
    /// 只轉換緊鄰中文或位於中文行尾的標點，保留 `3,000`、`10:30`、`file.txt` 與英文句子。
    nonisolated func convertingToFullwidthPunctuation() -> String {
        components(separatedBy: "\n").map { line in
            guard line.range(of: #"\p{Han}"#, options: .regularExpression) != nil else { return line }
            // 中文字、中文標點與全形字元
            let cjk = #"[\p{Han}\u3000-\u303F\uFF00-\uFFEF]"#
            var result = line
            for (half, full) in [(",", "，"), ("?", "？"), ("!", "！"), (":", "："), (";", "；")] {
                let mark = "\\" + half
                result = result.replacingOccurrences(
                    of: "(?<=\(cjk)) *\(mark) *|\(mark) *(?=\(cjk))|\(mark) *$",
                    with: full,
                    options: .regularExpression
                )
            }
            // 句點另外處理：避開副檔名、刪節號與「1.」這類編號
            return result.replacingOccurrences(
                of: "(?<=\(cjk))\\. *(?![A-Za-z0-9.])|(?<=[A-Za-z])\\. *(?=\(cjk))|(?<!\\.)\\. *$",
                with: "。",
                options: .regularExpression
            )
        }.joined(separator: "\n")
    }
}
