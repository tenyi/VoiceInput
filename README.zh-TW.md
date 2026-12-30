# VoiceInput

[![Test Suite](https://github.com/tenyi/VoiceInput/actions/workflows/test.yml/badge.svg)](https://github.com/tenyi/VoiceInput/actions/workflows/test.yml)

[English](README.md) | [繁體中文](README.zh-TW.md) | [简体中文](README.zh-CN.md)

VoiceInput 是一款 macOS 上的語音輸入工具，讓您可以透過語音將文字輸入到任何應用程式中。受到 [VoiceInk](https://github.com/Beingpax/VoiceInk) 的啟發，開發了這款工具，完全免費且自由，不需要授權。

## 功能特色

- **按住說話，放開轉寫**：使用修飾鍵（Command、Option、Fn）作為快捷鍵，按住開始錄音，放開後自動將文字插入到當前焦點的輸入框
- **即時語音辨識**：錄音期間即時顯示辨識結果
- **多語言支援**：支援繁體中文、簡體中文、英文、日文
- **靈活的設定**：可自訂快捷鍵、語言、切換自動插入功能
- **浮動面板**：錄音時顯示美觀的浮動膠囊視窗
- **LLM 智慧修正**：內建語言模型處理流程，可自動修正錯字與語句不順
- **自訂字典**：支援個人化詞彙取代規則（如將「水平致中」取代為「水平置中」）

## 支援的快捷鍵

| 快捷鍵 | 說明 |
|--------|------|
| 右邊 Command (⌘) | 預設快捷鍵 |
| 左邊 Command (⌘) | |
| 右邊 Option (⌥) | |
| 左邊 Option (⌥) | |
| Fn 鍵 | |

## 系統需求

- macOS 12.0 或更高版本
- 麥克風權限
- 語音辨識權限
- 輔助功能權限（用於模擬鍵盤輸入文字）

## 權限說明

首次使用時，系統會要求您授予以下權限：

1. **麥克風權限**：用於錄製您的語音
2. **語音辨識權限**：用於將語音轉換為文字
3. **輔助功能權限**：用於將文字輸入到其他應用程式中

## 安裝說明

### 從原始碼編譯

1. 複製專案：

   ```bash
   git clone https://github.com/tenyi/VoiceInput.git
   cd VoiceInput
   ```

2. 使用 Xcode 開啟 `VoiceInput.xcodeproj`

3. 在 Xcode 中設定您的開發者簽名

4. 編譯並執行 (⌘R)

### 設定權限

1. 首次執行後，系統會彈出權限請求對話框，請點擊「允許」
2. 若權限被拒絕，可前往 **系統偏好設定 > 隱私權與安全性** 手動開啟
3. 點擊選單列中的 VoiceInput 圖示，選擇「設定」來查看權限狀態

## 開發與測試

本專案採用 Protocol-Oriented 與依賴注入 (DI) 設計，並提供 100% 覆蓋核心業務模組的單元測試保護網。

### 執行測試套件

您可以使用 Xcode 內建測試工具，或直接在終端機中執行以下指令來跑單元測試：

```bash
xcodebuild test -project VoiceInput.xcodeproj -scheme VoiceInput -destination 'platform=macOS'
```

### 測試穩定性驗證

為確保代碼與測試的健壯性，專案附帶了一個穩定性驗證腳本，會連續執行 10 輪完整的測試套件：

```bash
sh run-tests-10x.sh
```

## 使用教學

### 基本操作

1. **開始錄音**：按住設定的快捷鍵（例如右邊 Command 或 Fn 鍵）
2. **說話**：對著麥克風說話
3. **停止並輸入**：放開快捷鍵，語音會自動轉換為文字並插入到您正在使用的輸入框中

### 設定

1. 點擊選單列中的 VoiceInput 圖示
2. 選擇「設定」開啟設定視窗
3. 您可以設定：
   - **辨識語言**：選擇語音辨識的語言
   - **快捷鍵**：選擇用於觸發錄音的按鍵
   - **自動插入**：切換轉錄完成後是否自動輸入文字

## 技術架構

- **語音辨識**：
  - **Apple Speech Framework**：macOS 內建的語音辨識服務，無需額外設定即可使用
  - **Whisper**：支援本地端 Whisper 模型，可離線使用且辨識效果更佳
  - **Cohere Transcribe 2.0**：支援本地端 Cohere 模型（`.gguf`），可離線使用且辨識速度快
- **音訊處理**：使用 AVAudioEngine 進行錄音
- **鍵盤模擬**：使用 CGEvent 模擬 Cmd+V 貼上文字
- **快捷鍵監控**：使用 CGEventTap 監聽鍵盤事件

## 推薦模型

### Cohere Transcribe 2.0（推薦給需要快速辨識的朋友）

如果您希望放開快捷鍵後盡快看到文字，推薦使用 Cohere Transcribe 2.0。模型採 Apache 2.0 授權，由 [transcribe.cpp](https://github.com/handy-computer/transcribe.cpp) 在本機離線執行，中英夾雜的語句也有不錯的效果。

在 M1 Pro 上以 101 句台灣華語語音實測：

| 模型 | 平均每句辨識時間 | 錯字率 |
|------|------------------|--------|
| Cohere Transcribe 2.0（Q4） | 0.17 秒 | 7.3% |
| Breeze ASR 25（q4） | 1.3 秒 | 9.5% |

實際速度與錯字率會因硬體及錄音內容而異。

**使用方法**：

1. 打開 VoiceInput 設定，前往「模型」頁面
2. 將「辨識引擎」設為「本機模型 (Whisper / Cohere)」
3. 按「下載 Cohere (1.4 GB)」，下載完成後會自動選用該模型

Cohere 的中文輸出為簡體，辨識語言設為繁體中文時，VoiceInput 會自動轉換為繁體。

從原始碼編譯前，請先執行 `./scripts/download-transcribe.sh` 下載所需框架。

### 聯發科 Breeze ASR 模型（僅推薦給說臺灣國語的朋友）

如果您說的是「臺灣國語」，也就是臺語腔調很重的國語，推薦使用聯發科（MediaTek）的 Breeze ASR 模型，它針對臺灣國語訓練過。若您沒有這種腔調，建議使用上述錯字率較低、速度也較快的 Cohere Transcribe 2.0。

**下載連結**：<https://huggingface.co/alan314159/Breeze-ASR-25-whispercpp/tree/main>

**推薦版本**：

- `ggml-model-q4_k.bin`（4 bit 量化）：平衡了模型大小與辨識效果，推薦首選
- `ggml-model-q8_k.bin`（8 bit 量化）：如果需要高精度且磁碟空間允許

**使用方法**：

1. 從上述連結下載 `ggml-model-q4_k.bin` 模型檔案
2. 打開 VoiceInput 設定
3. 前往「模型」頁面
4. 點擊「匯入模型」並選擇下載的模型檔案
5. 選擇該模型作為 Whisper 引擎

**為什麼選擇 Breeze ASR**：

- 針對臺灣國語訓練過，適合臺語腔調很重的使用者
- 經過 whisper.cpp 優化，可在 Apple Silicon 上高效運行
- 4 bit 量化版本體積小（約 900MB），記憶體佔用低

## LLM 智慧修正與自訂字典

除了本地端的語音辨識外，VoiceInput 也支援強大的後處理功能，讓輸入更精準：

### 智慧修正 (LLM Correction)

您可以設定 OpenAI 相容的 API 端點（支援官方 OpenAI、OpenRouter 等各種自訂供應商），讓語言模型自動為您修正轉錄文字的錯字。

**💡 強烈推薦使用 `google/gemini-2.5-flash-lite` 模型**：

- **速度極快**：修正步驟造成的延遲時間短
- **價格極便宜**：API 呼叫成本非常低，是日常大量語音輸入的完美選擇

### 自訂字典 (User Dictionary)

在設定中的「字典」分頁，您可以加入專屬的常用詞彙取代規則。系統會在最終文字輸出前，套用您的自訂字典，確保您的專有名詞或特定用語永遠正確無誤。

## 開發者

- 作者：Tenyi

## 授權

本專案採用 [Apache License 2.0](https://www.apache.org/licenses/LICENSE-2.0) 授權。
