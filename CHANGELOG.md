# 變更日誌 (CHANGELOG.md)

所有本專案的重大變更都將記錄於此檔案中。

本專案遵循 [Keep a Changelog](https://keepachangelog.com/zh-TW/1.1.0/) 版本格式。

---

## [1.2.0] - 2026-12-30

### 🚀 新增 (Added)
* **內建 Cohere Transcribe 2.0**：可在「模型」頁面直接下載（1.4 GB），於本機離線執行，推薦給需要快速辨識的使用者。模型匯入同時支援 `.gguf`。
* **全形標點轉換**：中文結果的半形標點自動轉為全形，預設開啟，可在轉錄設定頁關閉。
* **LLM 依前景 App 調整語氣**：依聊天、郵件、程式等情境附加風格提示，並將詞典項目作為專有名詞提供給 LLM。
* **自訂 Provider API 格式**：可選擇 OpenAI 相容、Anthropic 或 Ollama。
* **短句跳過 LLM 修正**：少於門檻字數（預設 10 字）的文字直接插入，設為 0 則一律修正。
* **歷史紀錄保留原文**：LLM 修正結果與原文不同時一併保存，並提供「複製原文」按鈕。

### ⚙️ 變更 (Changed)
* **縮短等待時間**：模型於背景預先載入，插入文字後可立即開始下一次錄音，切換語言不再重新載入模型。
* **可跳過 LLM 修正**：修正途中再按一次快捷鍵即插入原文；雲端端點逾時改為 10 秒。
* **誤觸處理**：短於 300 毫秒的按壓改為取消錄音。
* **Anthropic 預設模型**：改為 `claude-haiku-5-5`。
* **最低系統需求**：提高至 macOS 26.6。
* **README**：新增 Cohere Transcribe 2.0 說明，並同步三語版本。

### 🐛 修復 (Fixed)
* **簡轉繁無作用**：修正轉換未實際執行的問題，並避免誤改已是繁體的文字。
* **快捷鍵失效**：錄音啟動失敗後快捷鍵不再永久失效；授予輔助功能權限後自動生效，不需重開 App。
* **LLM 輸出截斷**：輸出被截斷時保留原文。
* **剪貼簿還原**：連續貼上時還原最初的剪貼簿內容。
* **詞典替換**：英數字詞條加上字詞邊界，避免誤換其他單字的一部分。

---

## [1.1.0] - 2026-10-04

### 🚀 新增 (Added)
* **全新 macOS 26 風格設定介面**：
  * **側邊欄導覽架構**：採用 `NavigationSplitView` 取代舊版橫向標籤頁，搭配 macOS 原生圓角彩色圖示（Squircle），各設定分頁結構清晰。
  * **主視覺卡片 (`SettingsPaneHeader`)**：各分頁頂部均配置專屬色彩、圖示與詳細繁體中文功能說明。
  * **分組表單 (`Form.grouped`)**：全分頁採用 macOS 現代系統設定分組樣式與邊距。
  * **狀態膠囊與權限視覺化**：麥克風、語音辨識、輔助功能權限採用彩色狀態膠囊，直觀呈現授權狀態。
  * **空狀態提示插圖**：模型管理、自訂字典與歷史紀錄均補齊優雅的空狀態圖示與說明。
  * **多語系本地化補齊**：繁體中文、英文與簡體中文本地化字串全面同步。

### ⚙️ 變更 (Changed)
* **視窗預設尺寸**：設定視窗尺寸擴大為 760×540（最小尺寸 680×480），搭配 `.unifiedCompact` 緊湊型標題列，大幅提升視覺舒適度與可操作性。
* **LLM 啟用整合**：將 LLM 自動修正總開關整合至分頁首部卡片右上角，操作更簡潔俐落。

---

## [1.0.0] - 2026-06-11

### 🚀 新增 (Added)
* **全量單元測試保護網**：補齊全專案 9 個核心服務（`AudioEngine`、`PermissionManager`、`InputSimulator`、`HistoryManager`、`KeychainHelper`、`TranscriptionManager`、`LLMService`、`HotkeyManager`、`WindowManager`、`SFSpeechTranscriptionService`）的 81 個單元測試案例，消除測試盲區。
* **可控時間測試機制**：新增 `Clock` / `SystemClock` / `TestClock` 抽象與實作，在測試中注入 `TestClock` 來跳過所有 `asyncAfter` 延遲，大幅度加速測試速度並提升穩定性。
* **Xcode Previews 安全護欄**：新增 `ProcessInfo.processInfo.isRunningForPreview` 守衛，阻止 Xcode 預覽環境下啟動全域 CGEventTap 或進行實際的麥克風錄音，避免佔用系統資源或導致 Swift Concurrency 鎖死。
* **自動化 10 輪測試驗證**：建立 [run-tests-10x.sh](file:///Users/tenyi/Projects/VoiceInput/run-tests-10x.sh) 連續測試套件穩定性驗證工具，以保證代碼與測試無 flaky 問題。
* **設定視窗與狀態本地化**：在 `en.lproj`、`zh-Hant.lproj`、`zh-Hans.lproj` 中補齊本地化翻譯，支援設定視窗標題隨系統語系動態變更。

### ⚙️ 變更 (Changed)
* **依賴注入 (DI) 重構**：重構 `VoiceInputViewModel` 支援 `HistoryManager`、`LLMSettingsViewModel`、`ModelManager` 的建構子注入，消除 ViewModel 與 AppDelegate 單例的硬耦合。
* **熱鍵效能精簡**：簡化全域 `CGEventTap` 事件監聽遮罩，僅保留對修飾鍵 `flagsChanged` 事件的監聽，移除了無效的 keyUp/keyDown 偵測，顯著降低系統 CPU 開銷。
* **AppStatusMessage 動態化**：重構 `AppStatusMessage` 常數為動態 `NSLocalizedString` 計算屬性，在無損相容原有 `String` 型別 API 的前提下，實現執行期 UI 狀態字串的動態本地化。
* **LLM 服務升級**：將 `LLMService` 的 Anthropic API 版本參數抽離為常量，並升級到最新推薦標準。

### 🐛 修復 (Fixed)
* **Swift 6 編譯警告歸零**：修復全專案在 Swift 6 / Concurrency / Actor Isolation 下的所有編譯警告，實現 0 warnings 乾淨編譯。
* **Keychain 競態修復**：使用 `NSLock` 鎖序列化 `KeychainHelper` 的 write 流程，防止在多執行緒環境下 `SecItemUpdate` 與 `SecItemAdd` 之間發生 TOCTOU 競態導致的寫入錯誤。
* **敏感資訊截斷與防漏**：修正了 `LLMServiceError` 在收到非 JSON 或超長 HTTP 錯誤響應時，會截斷並進行安全性過濾後再拋給 UI，防止洩露敏感堆疊。
* **持久化吞錯與職責解耦**：
  * 修復了 `HistoryManager` 中解碼損毀資料時的靜默吞錯與崩潰，提供安全 fallback 策略。
  * 將剪貼簿複製 `copyHistoryText` 自 `HistoryManager` 中剝離，移至 UI 層以實現職責分離。
* **Log 跳脫字元錯誤**：修正了 `logger.error` 語句中的雙反斜線跳脫字元 `\\(`，使其能正常印出錯誤描述。
* **Flaky 測試修正**：在 `viewModel_toggleRecording` 單元測試中，透過 TestClock Debounce Polling 替代固定時間 `sleep`，徹底根治測試隨機失敗的問題。
* **優雅退出 Flush 數據**：在 `applicationWillTerminate` 的 `_exit(0)` 強制退出前，加入 Keychain 寫入的同步 Flush 邏輯，保證用戶設定不遺失。
