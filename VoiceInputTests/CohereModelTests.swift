import AVFoundation
import CryptoKit
import Foundation
import Testing
@testable import VoiceInput

@Suite("Cohere 模型")
@MainActor
struct CohereModelTests {
    @Test("重複片段縮成一次，一般疊字不受影響", arguments: [
        ("好" + String(repeating: "嘻", count: 105) + "\u{FFFD}\u{FFFD}", "好嘻"),
        (String(repeating: "謝謝你", count: 9), "謝謝你"),
        ("對對對對，可以啊可以啊", "對對對對，可以啊可以啊")
    ])
    func collapsingRepetition(input: String, expected: String) {
        #expect(input.collapsingRepetition() == expected)
    }

    @Test("只含繁簡共用字集的短句也會轉為繁體", arguments: [
        ("万金公路", "萬金公路"), ("成果最惊人", "成果最驚人"), ("启动", "啟動")
    ])
    func convertingSimplifiedToTraditional(input: String, expected: String) {
        #expect(input.convertingSimplifiedToTraditional() == expected)
    }

    @Test("無效的模型檔回報載入失敗", arguments: ["gguf", "bin"])
    func invalidModel_throws(fileExtension: String) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).\(fileExtension)")
        try Data("not a model".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: WhisperError.modelLoadFailed) { try loadLocalSpeechModel(path: url.path) }
    }

    @Test("下載檔雜湊不符時不安裝")
    func installDownloadedModel_verifiesHash() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("download")
        let destination = directory.appendingPathComponent("Models/model.gguf")
        let data = Data("model".utf8)
        try data.write(to: source)

        #expect(throws: CocoaError.self) {
            try ModelManager.installDownloadedModel(from: source, to: destination, sha256: "bad")
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))

        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(try ModelManager.installDownloadedModel(from: source, to: destination, sha256: hash) == 5)
        #expect(try Data(contentsOf: destination) == data)
    }

    /// 需要真實模型與錄音：設定 TEST_RUNNER_COHERE_MODEL 與 TEST_RUNNER_COHERE_AUDIO 後執行
    @Test("真實模型可透過轉錄服務完成轉寫、中止並與 Whisper 共存",
          .enabled(if: ProcessInfo.processInfo.environment["COHERE_MODEL"] != nil))
    func realModel_transcribes() async throws {
        let environment = ProcessInfo.processInfo.environment
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: try #require(environment["COHERE_AUDIO"])))
        let paths = [environment["COHERE_MODEL"], environment["WHISPER_MODEL"], environment["COHERE_MODEL"]].compactMap { $0 }
        for path in paths {
            file.framePosition = 0
            let service = WhisperTranscriptionService(modelURL: URL(fileURLWithPath: path), language: "zh-TW")
            var results: [String] = []
            var failures = 0
            service.onTranscriptionResult = { result in
                switch result {
                case .success(let text): results.append(text)
                case .failure: failures += 1
                }
            }
            service.start()
            while file.framePosition < file.length {
                let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8000))
                try file.read(into: buffer)
                service.process(buffer: buffer)
                try await Task.sleep(for: .milliseconds(100))
            }
            let startedAt = Date()
            await withCheckedContinuation { continuation in
                service.stop { continuation.resume() }
            }
            print("RESULT \(URL(fileURLWithPath: path).lastPathComponent) stop=\(Date().timeIntervalSince(startedAt)) partials=\(results.count - 1) \(results.last ?? "")")
            #expect(failures == 0)
            #expect(results.last?.isEmpty == false)
        }

        // 中止旗標會停止推論，且之後仍可正常轉寫
        let model = try loadLocalSpeechModel(path: try #require(environment["COHERE_MODEL"]))
        let samples = [Float](repeating: 0.01, count: 16000 * 60)
        let flag = WhisperAbortFlag()
        let running = Task { try await model.transcribe(samples: samples, language: "zh-TW", abortFlag: flag) }
        try await Task.sleep(for: .milliseconds(200))
        flag.abort()
        await #expect(throws: CancellationError.self) { try await running.value }
        _ = try await model.transcribe(samples: Array(samples.prefix(16000)), language: "zh-TW", abortFlag: WhisperAbortFlag())
    }
}
