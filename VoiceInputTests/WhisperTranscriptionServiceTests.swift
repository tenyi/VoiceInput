import AVFoundation
import Foundation
import Testing
@testable import VoiceInput

/// 使用不存在的模型路徑:執行最終轉寫必定回報失敗,藉此判斷有沒有執行
@Suite("WhisperTranscriptionService")
@MainActor
struct WhisperTranscriptionServiceTests {

    private func makeRecordingService(onResult: @escaping () -> Void) async throws -> WhisperTranscriptionService {
        let service = WhisperTranscriptionService(modelURL: URL(fileURLWithPath: "/nonexistent/model.bin"))
        service.onTranscriptionResult = { _ in onResult() }
        service.start()
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600))
        buffer.frameLength = 1600
        service.process(buffer: buffer)
        try await Task.sleep(for: .milliseconds(50))
        return service
    }

    @Test("stop 會執行最終轉寫")
    func stop_runsFinalTranscription() async throws {
        var resultCount = 0
        let service = try await makeRecordingService { resultCount += 1 }

        await withCheckedContinuation { continuation in
            service.stop { continuation.resume() }
        }
        #expect(resultCount == 1)
    }

    @Test("cancel 不執行最終轉寫")
    func cancel_skipsFinalTranscription() async throws {
        var resultCount = 0
        let service = try await makeRecordingService { resultCount += 1 }

        service.cancel()
        try await Task.sleep(for: .milliseconds(100))
        #expect(resultCount == 0)
    }

    @Test("stop 後立即開始新錄音,舊錄音不再回報結果且完成回呼只呼叫一次")
    func restartAfterStop_discardsStaleResult() async throws {
        var resultCount = 0
        var completionCount = 0
        let service = try await makeRecordingService { resultCount += 1 }

        service.stop { completionCount += 1 }
        service.start()
        try await Task.sleep(for: .milliseconds(100))
        #expect(resultCount == 0)
        #expect(completionCount == 1)
    }
}
