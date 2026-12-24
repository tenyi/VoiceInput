import Foundation
import Speech
import AVFoundation
import os

/// 語音轉文字服務協議
protocol TranscriptionServiceProtocol {
    /// 轉錄結果回調
    var onTranscriptionResult: ((Result<String, Error>) -> Void)? { get set }

    /// 啟動服務
    func start()
    /// 停止服務（優雅停止：等待最終結果）
    /// - Parameter completion: 最終結果已回報（或確定不會再有結果）時呼叫一次
    func stop(completion: @escaping () -> Void)
    /// 取消服務：丟棄已收到的音訊，不產生最終結果
    func cancel()
    /// 處理音訊緩衝區
    func process(buffer: AVAudioPCMBuffer)
    /// 預先載入資源（如 Whisper 模型），避免第一次錄音才載入
    func preload()
}

extension TranscriptionServiceProtocol {
    func stop() {
        stop(completion: {})
    }

    func preload() {}
}

/// 使用 Apple SFSpeechRecognizer 的轉錄服務實作
@MainActor
final class SFSpeechTranscriptionService: TranscriptionServiceProtocol {
    nonisolated private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "VoiceInput", category: "TranscriptionService")

    /// SFSpeech 等待最終結果回調的超時時間（秒）
    nonisolated internal let finalizeTimeout: Double

    /// 轉錄結果回調
    var onTranscriptionResult: ((Result<String, Error>) -> Void)?

    /// 語音識別器，預設使用繁體中文 (zh-TW)
    private var speechRecognizer: SFSpeechRecognizer?
    /// 語音識別器工廠，主要用於單元測試注入
    private let speechRecognizerFactory: (Locale) -> SFSpeechRecognizer?
    /// 識別請求，處理音訊緩衝區
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    /// 識別任務，用於追蹤識別進度
    private var recognitionTask: SFSpeechRecognitionTask?
    /// 最終結果等待 timeout 計時器（T1-2：避免永久卡住）
    private var finalizeTimeoutTimer: Timer?
    /// 是否已進入「等待最終結果」狀態（防止重複清理）
    private var isWaitingForFinal = false
    /// stop() 傳入的完成回呼，於資源清理時呼叫
    private var stopCompletion: (() -> Void)?
    /// 提示辨識器優先辨識的專有名詞
    private let contextualStringsProvider: @MainActor () -> [String]

    init(
        speechRecognizerFactory: @escaping (Locale) -> SFSpeechRecognizer? = { SFSpeechRecognizer(locale: $0) },
        finalizeTimeout: Double = 1.5,
        contextualStringsProvider: @escaping @MainActor () -> [String] = { DictionaryManager.shared.vocabularyTerms() }
    ) {
        self.speechRecognizerFactory = speechRecognizerFactory
        self.finalizeTimeout = finalizeTimeout
        self.contextualStringsProvider = contextualStringsProvider
        self.speechRecognizer = speechRecognizerFactory(Locale(identifier: "zh-TW"))
    }

    /// 更新語言設定
    func updateLocale(identifier: String) {
        if speechRecognizer?.locale.identifier != identifier {
            speechRecognizer = speechRecognizerFactory(Locale(identifier: identifier))
            logger.info("語音識別語言已更新為: \(identifier)")
        }
    }

    /// 初始化並啟動識別請求
    func start() {
        // 確保舊狀態已清理（避免重複啟動）
        cleanupRecognition()

        recognitionRequest = SFSpeechAudioBufferRecognitionRequest()
        guard let recognitionRequest = recognitionRequest else {
            logger.error("無法建立識別請求 (Unable to create request)")
            return
        }
        // 啟用部分結果回報 (即時顯示)
        recognitionRequest.shouldReportPartialResults = true
        // 由辨識器自動加標點；詞典專有名詞作為辨識提示
        recognitionRequest.addsPunctuation = true
        recognitionRequest.contextualStrings = contextualStringsProvider()
        isWaitingForFinal = false
    }

    /// 優雅停止識別任務：
    /// 1. 先呼叫 endAudio() 告知不再有新音訊
    /// 2. 等待 isFinal callback（最多 1.5 秒）
    /// 3. 超時後才強制 cancel()（T1-2）
    func stop(completion: @escaping () -> Void) {
        logger.info("SFSpeechTranscriptionService: 開始優雅停止流程")
        stopCompletion = completion

        // 尚未開始辨識（未收到任何音訊），不會有最終結果
        guard recognitionTask != nil else {
            cleanupRecognition()
            return
        }

        // 通知 SFSpeech 不再有新音訊，觸發最終辨識
        recognitionRequest?.endAudio()
        isWaitingForFinal = true

        // T1-2：設定 timeout，超時才強制 cancel 並清理
        finalizeTimeoutTimer?.invalidate()
        finalizeTimeoutTimer = Timer.scheduledTimer(withTimeInterval: finalizeTimeout, repeats: false) { [weak self] _ in
            // C-3 修復:Timer 觸發後 hop 回 MainActor 再存取 @MainActor 隔離的狀態
            Task { @MainActor [weak self] in
                guard let self = self, self.isWaitingForFinal else { return }
                self.logger.warning("SFSpeechTranscriptionService: 等待最終結果逾時，強制 cancel")
                self.cleanupRecognition()
            }
        }
    }

    func cancel() {
        cleanupRecognition()
    }

    /// 處理接收到的音訊緩衝區
    func process(buffer: AVAudioPCMBuffer) {
        guard let recognitionRequest = recognitionRequest else { return }
        recognitionRequest.append(buffer)

        if recognitionTask == nil {
            guard let recognizer = speechRecognizer, recognizer.isAvailable else {
                let error = NSError(domain: "SFSpeechTranscriptionService", code: 1, userInfo: [NSLocalizedDescriptionKey: "語音識別器無法使用"])
                logger.error("語音識別器無法使用 (Speech recognizer not available)")
                onTranscriptionResult?(.failure(error))
                return
            }

            recognitionTask = recognizer.recognitionTask(with: recognitionRequest) { [weak self] result, error in
                // C-3 修復:SFSpeech callback 從其私有執行緒觸發,必須 hop 回 MainActor
                // 才能安全存取 @MainActor 隔離的狀態 (recognitionTask / cleanupRecognition 等)
                Task { @MainActor in
                    guard let self = self else { return }

                    // 優先處理識別結果
                    if let result = result {
                        self.handleRecognitionResult(
                            transcription: result.bestTranscription.formattedString,
                            isFinal: result.isFinal
                        )
                    }

                    // 處理錯誤
                    if let error = error {
                        self.handleRecognitionError(error)
                    }
                }
            }
        }
    }

    /// 處理語音識別結果 (方便單元測試直接測試此邏輯)
    internal func handleRecognitionResult(transcription: String, isFinal: Bool) {
        // 只要有轉錄內容就回報 (串流式更新)
        // SFSpeechRecognizer 會持續回調部分結果
        if !transcription.isEmpty {
            self.logger.info("轉錄結果: \(transcription)")
            self.onTranscriptionResult?(.success(transcription))
        }

        if isFinal {
            // 收到最終結果，取消 timeout 並清理資源
            self.logger.info("SFSpeechTranscriptionService: 收到 isFinal，清理資源")
            self.cleanupRecognition()
        }
    }

    /// 處理語音識別錯誤 (方便單元測試直接測試此邏輯)
    internal func handleRecognitionError(_ error: Error) {
        let nsError = error as NSError

        // 檢查是否為任務取消造成的正常終止 (例如主動停止錄音或清理 task 時觸發)
        let isCancellation = (nsError.domain == "kAFAssistantErrorDomain" && nsError.code == 216) ||
                             (nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError)

        // 檢查是否為「無語音」或「已取消」類型的非致命狀態
        let errorMessage = error.localizedDescription.lowercased()
        let benignErrors = [
            "no speech detected",
            "speech unavailable",
            "nothing was recorded",
            "unable to find speech",
            "operation was cancelled",
            "request was cancelled"
        ]

        if isCancellation || benignErrors.contains(where: { errorMessage.contains($0) }) {
            self.logger.info("忽略無語音或正常取消事件: \(error.localizedDescription)")
        } else {
            self.logger.error("識別錯誤 (Recognition error): \(error.localizedDescription)")
            self.onTranscriptionResult?(.failure(error))
        }
        self.cleanupRecognition()
    }

    /// 統一清理路徑：取消 timeout、cancel task、釋放 request
    internal func cleanupRecognition() {
        finalizeTimeoutTimer?.invalidate()
        finalizeTimeoutTimer = nil
        isWaitingForFinal = false
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest = nil
        logger.info("SFSpeechTranscriptionService: 資源已清理")

        let completion = stopCompletion
        stopCompletion = nil
        completion?()
    }
}
