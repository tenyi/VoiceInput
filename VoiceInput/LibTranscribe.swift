import CTranscribe
import Foundation
import os

/// 可在本機執行推論的語音模型
protocol LocalSpeechModel: Actor {
    /// - Throws: 被 `abortFlag` 中止時拋出 `CancellationError`
    func transcribe(samples: [Float], language: String?, abortFlag: WhisperAbortFlag) throws -> String
}

extension WhisperContext: LocalSpeechModel {}

/// 依副檔名選擇推論引擎：`.gguf` 使用 transcribe.cpp（Cohere Transcribe），其餘使用 whisper.cpp
nonisolated func loadLocalSpeechModel(path: String) throws -> any LocalSpeechModel {
    if path.lowercased().hasSuffix(".gguf") {
        return try CohereContext(modelPath: path)
    }
    return try WhisperContext(modelPath: path)
}

/// transcribe.cpp 於運算前查詢是否中止；可能在任意執行緒呼叫
nonisolated private func transcribeAbortCallback(_ data: UnsafeMutableRawPointer?) -> Bool {
    guard let data else { return false }
    return Unmanaged<WhisperAbortFlag>.fromOpaque(data).takeUnretainedValue().isAborted
}

/// 使用 transcribe.cpp C API 執行 Cohere Transcribe 模型
actor CohereContext: LocalSpeechModel {
    /// 由 `transcribe_open` 建立，同時持有模型
    private var session: OpaquePointer?
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "VoiceInput", category: "CohereContext")

    init(modelPath: String) throws {
        var session: OpaquePointer?
        let status = transcribe_open(modelPath, nil, nil, &session)
        guard status == TRANSCRIBE_OK, let session else {
            logger.error("無法載入 Cohere 模型: \(String(cString: transcribe_status_string(Int32(status.rawValue))))")
            throw WhisperError.modelLoadFailed
        }
        self.session = session
    }

    deinit {
        transcribe_session_free(session)
    }

    func transcribe(samples: [Float], language: String?, abortFlag: WhisperAbortFlag) throws -> String {
        // 排隊期間就已中止，不必開始推論
        guard !abortFlag.isAborted else { throw CancellationError() }
        guard let session else { throw WhisperError.notInitialized }

        transcribe_set_abort_callback(session, transcribeAbortCallback, Unmanaged.passUnretained(abortFlag).toOpaque())
        // 指標不持有旗標，確保它活到推論結束
        defer {
            transcribe_set_abort_callback(session, nil, nil)
            withExtendedLifetime(abortFlag) {}
        }

        var params = transcribe_run_params()
        transcribe_run_params_init(&params)
        params.timestamps = TRANSCRIBE_TIMESTAMPS_NONE
        params.transcript_style = TRANSCRIBE_TRANSCRIPT_STYLE_CLEAN

        func run() -> transcribe_status {
            samples.withUnsafeBufferPointer { buffer in
                transcribe_run(session, buffer.baseAddress, Int32(buffer.count), &params)
            }
        }
        let status: transcribe_status
        if let code = WhisperContext.whisperLanguageCode(from: language) {
            status = code.withCString { cString in
                params.language = cString
                return run()
            }
        } else {
            status = run()
        }

        guard !abortFlag.isAborted else { throw CancellationError() }
        var text = transcribe_full_text(session).map { String(cString: $0) } ?? ""
        switch status {
        case TRANSCRIBE_OK:
            break
        case TRANSCRIBE_ERR_OUTPUT_REPETITION, TRANSCRIBE_ERR_OUTPUT_TRUNCATED:
            // 模型重複輸出或超過長度上限：保留已辨識的內容，收斂重複的片段
            logger.warning("Cohere 輸出不完整: \(String(cString: transcribe_status_string(Int32(status.rawValue))))")
            text = text.collapsingRepetition()
        default:
            logger.error("transcribe_run 失敗: \(String(cString: transcribe_status_string(Int32(status.rawValue))))")
            throw WhisperError.whisperCoreFailed
        }

        // Cohere 的中文一律輸出簡體，不需判斷是否已是繁體
        if language == "zh-TW" {
            text = text.convertingSimplifiedToTraditional()
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension String {
    /// 移除無效字元，並將連續重複 8 次以上的片段（1 到 8 個字）縮成一次
    nonisolated func collapsingRepetition() -> String {
        replacingOccurrences(of: "\u{FFFD}", with: "")
            .replacingOccurrences(of: #"(.{1,8}?)\1{7,}"#, with: "$1", options: .regularExpression)
    }
}
