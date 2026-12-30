# VoiceInput

[![Test Suite](https://github.com/tenyi/VoiceInput/actions/workflows/test.yml/badge.svg)](https://github.com/tenyi/VoiceInput/actions/workflows/test.yml)

[English](README.md) | [繁體中文](README.zh-TW.md) | [简体中文](README.zh-CN.md)

VoiceInput is a macOS voice input tool that lets you dictate text into any application. Inspired by [VoiceInk](https://github.com/Beingpax/VoiceInk), this tool is completely free and open, with no license required.

## Features

- **Push-to-talk**: Use modifier keys (Command, Option, Fn) as hotkeys — hold to record, release to transcribe and insert text into the focused input field
- **Real-time recognition**: Live transcription results displayed while recording
- **Multi-language support**: Traditional Chinese, Simplified Chinese, English, Japanese
- **Flexible settings**: Customizable hotkey, language, and auto-insert toggle
- **Floating panel**: A sleek floating capsule window displayed during recording
- **LLM smart correction**: Built-in language model pipeline to automatically fix typos and awkward phrasing
- **Custom dictionary**: Personalized word replacement rules (e.g., replace "water level center" with "horizontally centered")

## Supported Hotkeys

| Hotkey | Description |
|--------|-------------|
| Right Command (⌘) | Default hotkey |
| Left Command (⌘) | |
| Right Option (⌥) | |
| Left Option (⌥) | |
| Fn key | |

## System Requirements

- macOS 26.6 or later
- Microphone permission
- Speech recognition permission
- Accessibility permission (for simulating keyboard input)

## Permissions

On first launch, the system will prompt you to grant the following permissions:

1. **Microphone**: To record your voice
2. **Speech Recognition**: To convert speech to text
3. **Accessibility**: To insert text into other applications

## Installation

### Build from Source

1. Clone the repository:

   ```bash
   git clone https://github.com/tenyi/VoiceInput.git
   cd VoiceInput
   ```

2. Open `VoiceInput.xcodeproj` in Xcode

3. Configure your developer signing in Xcode

4. Build and run (⌘R)

### Configure Permissions

1. On first launch, a permission dialog will appear — click "Allow"
2. If permission is denied, go to **System Preferences > Privacy & Security** to enable manually
3. Click the VoiceInput icon in the menu bar and select "Settings" to check permission status

## Development & Testing

This project is built using a Protocol-Oriented design and Dependency Injection (DI), providing 100% test coverage for core business modules.

### Run Test Suite

You can run unit tests using Xcode's built-in testing tools, or execute the following command directly in the terminal:

```bash
xcodebuild test -project VoiceInput.xcodeproj -scheme VoiceInput -destination 'platform=macOS'
```

### Test Stability Validation

To ensure code and test robustness, the project includes a stability validation script that runs the full test suite 10 times consecutively:

```bash
sh run-tests-10x.sh
```

## Usage

### Basic Operation

1. **Start recording**: Hold the configured hotkey (e.g., Right Command or Fn)
2. **Speak**: Talk into your microphone
3. **Stop and insert**: Release the hotkey — your speech is automatically converted to text and inserted into the active input field

### Settings

1. Click the VoiceInput icon in the menu bar
2. Select "Settings" to open the settings window
3. You can configure:
   - **Recognition language**: Choose the language for speech recognition
   - **Hotkey**: Choose the key to trigger recording
   - **Auto-insert**: Toggle whether text is automatically inserted after transcription

## Technical Architecture

- **Speech recognition**:
  - **Apple Speech Framework**: Built-in macOS speech recognition, works out of the box
  - **Whisper**: Local Whisper model support for offline use with better accuracy
  - **Cohere Transcribe 2.0**: Local Cohere model support (`.gguf`) for fast offline recognition
- **Audio processing**: AVAudioEngine for recording
- **Keyboard simulation**: CGEvent to simulate Cmd+V paste
- **Hotkey monitoring**: CGEventTap to listen for keyboard events

## Recommended Models

### Cohere Transcribe 2.0 (Recommended for fast recognition)

If you want text to appear as soon as possible after you release the hotkey, we recommend Cohere Transcribe 2.0. The model is licensed under Apache 2.0 and runs offline on your Mac through [transcribe.cpp](https://github.com/handy-computer/transcribe.cpp). It also handles mixed Chinese and English speech well.

Measured on an M1 Pro with 101 sentences of Taiwanese Mandarin speech:

| Model | Average time per sentence | Error rate |
|-------|---------------------------|------------|
| Cohere Transcribe 2.0 (Q4) | 0.17 s | 7.3% |
| Breeze ASR 25 (q4) | 1.3 s | 9.5% |

Actual speed and error rate vary with your hardware and recordings.

**How to use**:

1. Open VoiceInput settings and go to the "Model" tab
2. Set "Engine" to "Local Model (Whisper / Cohere)"
3. Click "Download Cohere (1.4 GB)"; the model is selected automatically once the download finishes

Cohere outputs Chinese in Simplified characters. When the recognition language is Traditional Chinese, VoiceInput converts the text automatically.

Before building from source, run `./scripts/download-transcribe.sh` to download the required framework.

### MediaTek Breeze ASR (Recommended only for speakers with a strong Taiwanese accent)

If you speak "Taiwan Guoyu" (臺灣國語), meaning Mandarin with a strong Taiwanese (Hokkien) accent, we recommend the Breeze ASR model by MediaTek, which has been trained for this accent. If you do not have this accent, we suggest Cohere Transcribe 2.0 above, which has a lower error rate and is faster.

**Download**: <https://huggingface.co/alan314159/Breeze-ASR-25-whispercpp/tree/main>

**Recommended versions**:

- `ggml-model-q4_k.bin` (4-bit quantized): Best balance of size and accuracy — recommended first choice
- `ggml-model-q8_k.bin` (8-bit quantized): For higher accuracy when disk space allows

**How to use**:

1. Download `ggml-model-q4_k.bin` from the link above
2. Open VoiceInput settings
3. Go to the "Model" tab
4. Click "Import Model" and select the downloaded file
5. Select the model as the Whisper engine

**Why Breeze ASR**:

- Trained for Taiwan Guoyu, so it suits speakers with a strong Taiwanese (Hokkien) accent
- Optimized for whisper.cpp, runs efficiently on Apple Silicon
- 4-bit quantized version is compact (~900 MB) with low memory footprint

## LLM Smart Correction & Custom Dictionary

In addition to local speech recognition, VoiceInput supports powerful post-processing features for more accurate input:

### LLM Correction

Configure an OpenAI-compatible API endpoint (supports official OpenAI, OpenRouter, and custom providers) to let a language model automatically correct transcription errors.

**💡 Strongly recommended: `google/gemini-2.5-flash-lite`**:

- **Ultra-fast**: Minimal latency added by the correction step
- **Very affordable**: Extremely low API cost — perfect for heavy daily voice input

### Custom Dictionary (User Dictionary)

In the "Dictionary" tab of settings, add your own word replacement rules. The custom dictionary is applied before final text output, ensuring your proper nouns and specific terminology are always correct.

## Author

- Tenyi

## License

This project is licensed under the [Apache License 2.0](https://www.apache.org/licenses/LICENSE-2.0).
