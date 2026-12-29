import Foundation

/// 語音識別引擎選項
enum SpeechRecognitionEngine: String, CaseIterable, Identifiable {
    case apple = "Apple 系統語音辨識"
    /// 本機模型（Whisper 或 Cohere Transcribe）；rawValue 已存於使用者設定，不可變更
    case whisper = "Whisper (Local)"

    var id: String { self.rawValue }

    /// 設定介面顯示的名稱
    var displayName: String {
        switch self {
        case .apple: return rawValue
        case .whisper: return String(localized: "model.engine.local")
        }
    }
}
