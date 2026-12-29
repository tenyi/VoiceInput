import Foundation
import os

#if canImport(whisper)
import whisper
#else
#error("Unable to import whisper module. Please check whisper.xcframework linkage.")
#endif

/// 從 WhisperContext 外部中止進行中推論的旗標（推論期間 actor 被佔用，無法透過 actor 方法通知）
nonisolated final class WhisperAbortFlag: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: false)

    var isAborted: Bool { state.withLock { $0 } }

    func abort() {
        state.withLock { $0 = true }
    }
}

/// whisper.cpp 於運算前查詢是否中止；可能在任意執行緒呼叫
nonisolated private func whisperAbortCallback(_ data: UnsafeMutableRawPointer?) -> Bool {
    guard let data else { return false }
    return Unmanaged<WhisperAbortFlag>.fromOpaque(data).takeUnretainedValue().isAborted
}

actor WhisperContext {
    private var context: OpaquePointer?
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "VoiceInput", category: "WhisperContext")

    init(modelPath: String) throws {
        var params = whisper_context_default_params()
#if targetEnvironment(simulator)
        params.use_gpu = false
#else
        params.flash_attn = true
#endif

        guard let context = whisper_init_from_file_with_params(modelPath, params) else {
            logger.error("無法載入 whisper 模型: \(modelPath)")
            throw WhisperError.modelLoadFailed
        }

        self.context = context
    }

    deinit {
        if let context {
            whisper_free(context)
        }
    }

    /// - Throws: 被 `abortFlag` 中止時拋出 `CancellationError`
    func transcribe(samples: [Float], language: String?, abortFlag: WhisperAbortFlag = WhisperAbortFlag()) throws -> String {
        // 排隊期間就已中止，不必開始推論
        guard !abortFlag.isAborted else { throw CancellationError() }
        guard let context else {
            throw WhisperError.notInitialized
        }

        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        params.print_realtime = false
        params.print_progress = false
        params.print_timestamps = false
        params.print_special = false
        params.translate = false
        params.no_context = true
        params.single_segment = false
        // 溫度大於 0 會讓 greedy 解碼跑 best_of 個候選，明顯變慢；解碼失敗時仍會依 temperature_inc 升溫重試
        params.temperature = 0
        params.offset_ms = 0
        params.n_threads = Int32(Self.pCoreCount)
        params.abort_callback = whisperAbortCallback
        params.abort_callback_user_data = Unmanaged.passUnretained(abortFlag).toOpaque()
        // 指標不持有旗標，確保它活到推論結束
        defer { withExtendedLifetime(abortFlag) {} }

        whisper_reset_timings(context)
        let langCode = Self.whisperLanguageCode(from: language)
        let result: Int32
        if let langCode = langCode {
            result = langCode.withCString { cStr in
                params.language = cStr
                return samples.withUnsafeBufferPointer { buffer in
                    whisper_full(context, params, buffer.baseAddress, Int32(buffer.count))
                }
            }
        } else {
            params.language = nil
            result = samples.withUnsafeBufferPointer { buffer in
                whisper_full(context, params, buffer.baseAddress, Int32(buffer.count))
            }
        }

        guard !abortFlag.isAborted else { throw CancellationError() }
        guard result == 0 else {
            logger.error("whisper_full 失敗，result=\(result)")
            throw WhisperError.whisperCoreFailed
        }

        let count = whisper_full_n_segments(context)
        var text = ""
        text.reserveCapacity(Int(count) * 8)
        for i in 0..<count {
            if let segment = whisper_full_get_segment_text(context, i) {
                text += String(cString: segment)
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func whisperLanguageCode(from selectedLanguage: String?) -> String? {
        guard let selectedLanguage else { return nil }

        switch selectedLanguage {
        case "zh-TW", "zh-CN":
            return "zh"
        case "en-US":
            return "en"
        case "ja-JP":
            return "ja"
        default:
            return nil
        }
    }

    /// L-2 修復:使用 Apple Silicon P-core 數量作為 whisper 執行緒數,
    /// 而非全部核心 - 2。whisper.cpp 主要受計算瓶頸限制,P-core 效能遠優於 E-core。
    private static let pCoreCount: Int = {
        var size = MemoryLayout<Int32>.size
        var count: Int32 = 0
        sysctlbyname("hw.perflevel0.physicalcpu", &count, &size, nil, 0)
        // Fallback:若 sysctl 回傳 0 (非 Apple Silicon),使用全部核心 - 2
        return count > 0 ? Int(count) : max(1, ProcessInfo.processInfo.processorCount - 2)
    }()
}
