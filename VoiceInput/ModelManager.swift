import Foundation
import Combine
import SwiftUI
import AppKit
import CryptoKit
import UniformTypeIdentifiers
import os

/// 可在 App 內下載的模型
struct DownloadableModel: Sendable {
    let name: String
    let fileName: String
    let url: URL
    let sha256: String

    /// 網址固定在特定版本，確保檔案內容與 sha256 相符
    static let cohereTranscribe2 = DownloadableModel(
        name: "Cohere Transcribe 2.0",
        fileName: "cohere-transcribe-2.0-Q4_K_M.gguf",
        url: URL(string: "https://huggingface.co/handy-computer/cohere-transcribe-2.0-gguf/resolve/c5ee570b152bafdede71a08da15a10526d889209/cohere-transcribe-2.0-Q4_K_M.gguf")!,
        sha256: "27ce7f9d9a69bf00353e8d69a17a4a79f070fad993a3e836ab76514589da8890"
    )
}

/// 負責管理本機模型下載、導入、刪除、選擇的管理器
@MainActor
class ModelManager: ObservableObject {
    /// 日誌記錄器
    nonisolated private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "VoiceInput", category: "ModelManager")

    /// 已導入的模型列表資料 (JSON 編碼格式)
    @AppStorage("importedModels") private var importedModelsData: Data = Data()
    
    /// 檔案系統提供者，用於依賴注入
    private let fileSystem: FileSystemProtocol
    
    /// UserDefaults，用於依賴注入
    private let userDefaults: UserDefaults
    /// 已導入的模型列表
    @Published var importedModels: [ImportedModel] = []

    /// 是否正在導入模型
    @Published var isImportingModel = false

    /// 模型導入進度 (0.0 - 1.0)
    @Published var modelImportProgress: Double = 0.0

    /// 模型導入錯誤訊息
    @Published var modelImportError: String?

    /// 模型導入速度文字
    @Published var modelImportSpeed: String = ""

    /// 模型導入剩餘時間文字
    @Published var modelImportRemainingTime: String = ""
    /// H-2 修復:保存失敗時通知 UI 層
    @Published var lastSaveError: String?

    /// 是否正在下載模型（下載期間 isImportingModel 也為 true）
    @Published private(set) var isDownloadingModel = false
    private var downloadTask: URLSessionDownloadTask?
    private var downloadProgressObservation: NSKeyValueObservation?

    /// 模型儲存目錄
    let modelsDirectory: URL

    /// 當前選擇的模型路徑
    @AppStorage("whisperModelPath") var whisperModelPath: String = ""

    /// 選擇模型後發出，供 ViewModel 立即預載
    let modelSelected = PassthroughSubject<Void, Never>()

    init(userDefaults: UserDefaults, fileSystem: FileSystemProtocol) {
        self.userDefaults = userDefaults
        self.fileSystem = fileSystem
        self._importedModelsData = AppStorage(wrappedValue: Data(), "importedModels", store: userDefaults)
        self._whisperModelPath = AppStorage(wrappedValue: "", "whisperModelPath", store: userDefaults)
        
        // 初始化目錄
        let appSupport = fileSystem.applicationSupportDirectory ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let bundleID = Bundle.main.bundleIdentifier ?? "VoiceInput"
        modelsDirectory = appSupport.appendingPathComponent(bundleID).appendingPathComponent("Models")

        // 載入已導入的模型列表
        loadModels()
    }

    convenience init() {
        self.init(userDefaults: .standard, fileSystem: DefaultFileSystem.shared)
    }

    // MARK: - 模型列表管理

    /// 載入已導入的模型列表
    func loadModels() {
        guard !importedModelsData.isEmpty else { return }
        do {
            // H-2 修復:decode 成功才取代,失敗時保留 importedModels 既有資料
            let decoded = try JSONDecoder().decode([ImportedModel].self, from: importedModelsData)
            importedModels = decoded
            logger.info("已載入 \(self.importedModels.count) 個已導入的模型")
        } catch {
            logger.error("無法載入已導入的模型列表: \(error.localizedDescription)")
            lastSaveError = "模型列表讀取失敗: \(error.localizedDescription)"
        }
    }

    /// 保存已導入的模型列表
    private func saveModels() {
        do {
            importedModelsData = try JSONEncoder().encode(importedModels)
        } catch {
            logger.error("無法保存模型列表: \(error.localizedDescription)")
            lastSaveError = "模型列表保存失敗: \(error.localizedDescription)"
        }
    }

    // MARK: - 模型導入

    /// 導入模型（從檔案選擇器選擇）
    func importModel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        // H-7 修復:顯式檢查 UTType,失敗時 logger.error 並 fallback 到 UTType.data。
        // 原本 compactMap { $0 } 會在 UTType 為 nil 時靜默把 allowedContentTypes 設為空陣列,
        // 導致 NSOpenPanel 拒絕所有檔案而使用者毫無頭緒。
        let modelTypes = ["bin", "gguf"].compactMap { UTType(filenameExtension: $0) }
        if modelTypes.count == 2 {
            panel.allowedContentTypes = modelTypes
        } else {
            logger.error("UTType 解析 'bin' 或 'gguf' 失敗,fallback 到 UTType.data")
            panel.allowedContentTypes = [.data]
        }
        panel.message = "選擇 Whisper (.bin) 或 Cohere (.gguf) 模型檔案"

        panel.begin { [weak self] result in
            guard let self = self, result == .OK, let sourceURL = panel.url else { return }

            DispatchQueue.main.async {
                self.importModelFromURL(sourceURL)
            }
        }
    }

    /// 從指定 URL 導入模型
    func importModelFromURL(_ sourceURL: URL) {
        // 進入匯入狀態
        self.isImportingModel = true
        self.modelImportError = nil
        self.modelImportProgress = 0.0
        self.modelImportSpeed = "準備中..."
        self.modelImportRemainingTime = "計算中..."

        // 取得模型名稱（不含副檔名）
        let modelName = sourceURL.deletingPathExtension().lastPathComponent
        let fileExtension = sourceURL.pathExtension.lowercased() == "gguf" ? "gguf" : "bin"
        let destinationFileName = "\(modelName).\(fileExtension)"
        let destinationURL = modelsDirectory.appendingPathComponent(destinationFileName)

        // 檢查是否已存在
        if importedModels.contains(where: { $0.fileName == destinationFileName }) {
            self.modelImportError = "模型已存在: \(destinationFileName)"
            self.isImportingModel = false
            return
        }

        // 在背景執行複製操作
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }

            do {
                // 確保目錄存在
                try self.fileSystem.createDirectory(at: self.modelsDirectory, withIntermediateDirectories: true, attributes: nil)

                // 取得檔案大小
                let fileSize = (try? self.fileSystem.getFileSize(at: sourceURL)) ?? 0

                // 開始複製
                DispatchQueue.main.async {
                    self.modelImportSpeed = "正在複製..."
                    self.modelImportProgress = 0.5
                }

                if self.fileSystem.fileExists(atPath: destinationURL.path) {
                    try self.fileSystem.removeItem(at: destinationURL)
                }

                try self.fileSystem.copyItem(at: sourceURL, to: destinationURL)

                // 建立新模型物件
                let newModel = ImportedModel(name: modelName, fileName: destinationFileName, fileSize: Int64(fileSize))

                DispatchQueue.main.async {
                    self.addAndSelect(newModel)
                    self.logger.info("模型導入成功: \(destinationFileName)，儲存於: \(destinationURL.path)")
                    self.isImportingModel = false
                }
            } catch {
                DispatchQueue.main.async {
                    self.modelImportError = "導入失敗: \(error.localizedDescription)"
                    self.isImportingModel = false
                    self.logger.error("模型導入失敗: \(error.localizedDescription)")
                }
            }
        }
    }

    /// 將模型加入列表並自動選擇
    private func addAndSelect(_ model: ImportedModel) {
        importedModels.append(model)
        saveModels()
        selectModel(model)
    }

    // MARK: - 模型下載

    /// 下載模型，驗證雜湊後加入列表
    func downloadModel(_ model: DownloadableModel) {
        guard !isImportingModel, !importedModels.contains(where: { $0.fileName == model.fileName }) else { return }
        isImportingModel = true
        isDownloadingModel = true
        modelImportError = nil
        modelImportProgress = 0
        modelImportSpeed = ""
        modelImportRemainingTime = ""

        let destinationURL = modelsDirectory.appendingPathComponent(model.fileName)
        let task = URLSession.shared.downloadTask(with: model.url) { [weak self] temporaryURL, response, error in
            // 暫存檔在此 closure 結束後即被系統刪除，必須在這裡同步搬移
            let result = Result {
                if let error { throw error }
                guard let temporaryURL, (response as? HTTPURLResponse)?.statusCode == 200 else {
                    throw URLError(.badServerResponse)
                }
                return try Self.installDownloadedModel(from: temporaryURL, to: destinationURL, sha256: model.sha256)
            }
            Task { @MainActor [weak self] in
                self?.finishDownload(model, result: result)
            }
        }
        downloadProgressObservation = task.progress.observe(\.fractionCompleted) { [weak self] progress, _ in
            let fraction = progress.fractionCompleted
            Task { @MainActor [weak self] in
                // 進度回報非常頻繁，變化達 0.5% 才更新介面
                guard let self, self.isDownloadingModel, fraction - self.modelImportProgress >= 0.005 else { return }
                self.modelImportProgress = fraction
            }
        }
        downloadTask = task
        task.resume()
    }

    /// 取消進行中的下載
    func cancelDownload() {
        downloadTask?.cancel()
    }

    private func finishDownload(_ model: DownloadableModel, result: Result<Int64, Error>) {
        downloadTask = nil
        downloadProgressObservation = nil
        isDownloadingModel = false
        isImportingModel = false
        switch result {
        case .success(let fileSize):
            addAndSelect(ImportedModel(name: model.name, fileName: model.fileName, fileSize: fileSize))
            logger.info("模型下載成功: \(model.fileName)")
        case .failure(let error):
            // 使用者主動取消，不顯示錯誤
            if (error as? URLError)?.code == .cancelled { return }
            modelImportError = "下載失敗: \(error.localizedDescription)"
            logger.error("模型下載失敗: \(error.localizedDescription)")
        }
    }

    /// 驗證雜湊後搬移到模型目錄
    /// - Returns: 檔案大小（bytes）
    nonisolated static func installDownloadedModel(from source: URL, to destination: URL, sha256: String) throws -> Int64 {
        let file = try FileHandle(forReadingFrom: source)
        defer { try? file.close() }
        var hasher = SHA256()
        var size: Int64 = 0
        // 分段讀取，避免把整個模型載入記憶體
        while try autoreleasepool(invoking: {
            guard let chunk = try file.read(upToCount: 8 << 20), !chunk.isEmpty else { return false }
            hasher.update(data: chunk)
            size += Int64(chunk.count)
            return true
        }) {}
        guard hasher.finalize().map({ String(format: "%02x", $0) }).joined() == sha256 else {
            throw CocoaError(.fileReadCorruptFile)
        }

        let manager = FileManager.default
        try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if manager.fileExists(atPath: destination.path) {
            try manager.removeItem(at: destination)
        }
        try manager.moveItem(at: source, to: destination)
        return size
    }

    // MARK: - 模型刪除

    /// 刪除模型
    func deleteModel(_ model: ImportedModel) {
        let modelURL = modelsDirectory.appendingPathComponent(model.fileName)

        do {
            // 刪除檔案
            if fileSystem.fileExists(atPath: modelURL.path) {
                try fileSystem.removeItem(at: modelURL)
            }

            // 從列表移除
            importedModels.removeAll { $0.id == model.id }
            saveModels()

            // 如果當前選擇的模型被刪除，清除選擇
            if whisperModelPath == modelURL.path {
                whisperModelPath = ""
            }

            logger.info("模型已刪除: \(model.fileName)")
        } catch {
            logger.error("刪除模型失敗: \(error.localizedDescription)")
        }
    }

    // MARK: - 模型選擇

    /// 選擇已導入的模型
    func selectModel(_ model: ImportedModel) {
        let modelURL = modelsDirectory.appendingPathComponent(model.fileName)
        whisperModelPath = modelURL.path
        logger.info("已選擇模型: \(model.fileName)")
        modelSelected.send()
    }

    /// 取得目前選擇模型的 URL
    func getSelectedModelURL() -> URL? {
        if !whisperModelPath.isEmpty {
            return URL(fileURLWithPath: whisperModelPath)
        }
        return nil
    }

    /// 檢查模型檔案是否存在
    func modelExists(_ model: ImportedModel) -> Bool {
        let modelURL = modelsDirectory.appendingPathComponent(model.fileName)
        return fileSystem.fileExists(atPath: modelURL.path)
    }

    /// 在 Finder 中顯示模型
    func showModelInFinder(_ model: ImportedModel) {
        let modelURL = modelsDirectory.appendingPathComponent(model.fileName)
        NSWorkspace.shared.selectFile(modelURL.path, inFileViewerRootedAtPath: modelsDirectory.path)
    }
}
