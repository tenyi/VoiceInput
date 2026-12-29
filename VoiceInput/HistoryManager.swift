import Foundation
import Combine
import os

/// 轉錄歷史紀錄單元
struct TranscriptionHistoryItem: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    let text: String
    /// LLM 修正前的原文；未經修正或內容相同時為 nil
    var rawText: String? = nil
    let createdAt: Date
}

/// 負責轉錄歷史紀錄的管理與持久化
@MainActor
class HistoryManager: ObservableObject {
    @Published var transcriptionHistory: [TranscriptionHistoryItem] = []
    /// H-2 修復:保存失敗時通知 UI 層
    @Published var lastSaveError: String?
    
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "VoiceInput", category: "HistoryManager")
    
    /// 檔案系統提供者，用於依賴注入
    nonisolated private let fileSystem: FileSystemProtocol
    
    /// 轉錄歷史紀錄檔案儲存路徑 (Application Support/VoiceInput/transcription_history.json)
    private var transcriptionHistoryFileURL: URL {
        let appSupport = fileSystem.applicationSupportDirectory ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = appSupport.appendingPathComponent("VoiceInput", isDirectory: true)
        return dir.appendingPathComponent("transcription_history.json")
    }
    
    init(fileSystem: FileSystemProtocol) {
        self.fileSystem = fileSystem
        // 直接同步載入，確保初始化完成後 transcriptionHistory 已有資料
        loadTranscriptionHistory()
    }

    convenience init() {
        self.init(fileSystem: DefaultFileSystem.shared)
    }
    
    /// 載入轉錄歷史（最多保留 10 筆）
    private func loadTranscriptionHistory() {
        let fileURL = transcriptionHistoryFileURL
        guard fileSystem.fileExists(atPath: fileURL.path) else {
            transcriptionHistory = []
            return
        }

        do {
            let data = try fileSystem.data(contentsOf: fileURL)
            let decoded = try JSONDecoder().decode([TranscriptionHistoryItem].self, from: data)
            transcriptionHistory = Array(decoded.sorted(by: { $0.createdAt > $1.createdAt }).prefix(10))
        } catch {
            logger.error("無法載入轉錄歷史: \(error.localizedDescription)")
            transcriptionHistory = []
        }
    }

    /// 保存轉錄歷史（最多保留 10 筆）
    private func saveTranscriptionHistory() {
        do {
            let historyToSave = Array(transcriptionHistory.prefix(10))
            let data = try JSONEncoder().encode(historyToSave)
            let fileURL = transcriptionHistoryFileURL
            let directory = fileURL.deletingLastPathComponent()
            // 確保資料夾存在
            try fileSystem.createDirectory(at: directory, withIntermediateDirectories: true, attributes: nil)
            try fileSystem.write(data, to: fileURL, options: .atomic)
        } catch {
            logger.error("無法保存轉錄歷史: \(error.localizedDescription)")
            lastSaveError = String(format: NSLocalizedString("history.save.failed", value: "歷史紀錄保存失敗: %@", comment: ""), error.localizedDescription)
        }
    }
    
    /// 添加轉錄歷史（僅保留最近 10 筆）
    /// - Parameter rawText: LLM 修正前的原文，與 `text` 不同時才保存
    func addHistoryIfNeeded(_ text: String, rawText: String? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != AppStatusMessage.waitingForInput, !trimmed.hasPrefix(AppStatusMessage.recognitionErrorPrefix) else {
            return
        }

        let trimmedRaw = rawText?.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = TranscriptionHistoryItem(
            text: trimmed,
            rawText: trimmedRaw == trimmed ? nil : trimmedRaw,
            createdAt: Date()
        )
        transcriptionHistory.insert(item, at: 0)
        if transcriptionHistory.count > 10 {
            transcriptionHistory = Array(transcriptionHistory.prefix(10))
        }
        saveTranscriptionHistory()
    }

    /// 刪除指定歷史紀錄
    func deleteHistoryItem(_ item: TranscriptionHistoryItem) {
        transcriptionHistory.removeAll { $0.id == item.id }
        saveTranscriptionHistory()
    }
}
