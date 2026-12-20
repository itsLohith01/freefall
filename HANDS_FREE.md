# Freefall — Hands-Free Fork (`itsLohith01/freefall`)

A focused macOS upgrade built on top of upstream [`walidboulanouar/freefall`](https://github.com/walidboulanouar/freefall) (base commit `67d3757`, MIT License) that adds a local-VAD hands-free voice loop, idle-frame suppression, live status overlays, a timed high-risk confirmation countdown, and JSON action-array batching—without adding new paid services or extra dependencies.

> **Privacy & keys:** This fork never commits or reads `.env` files. API keys stay in the macOS login Keychain or process environment, just like upstream.

## What was added

| Area | Change | Key files |
|---|---|---|
| **Hands-free mode & local VAD** | Toggle **Hands-free** next to **Live** in the menu bar popover. The mic stays open locally and is gated by a pure-Swift `EnergyVAD` (mirroring `src/freefall/audio/vad.py`) plus Python-side gating in `LiveAgent._audio()`, so silence sends no audio to Gemini. `⌃Space` switches to **mute / unmute** while Hands-free is on (stays hold-to-talk when off). Speech start triggers barge-in to stop TTS/live voice and pause pending actions. | `app/Sources/FreefallApp/AppState.swift`, `PopoverView.swift`, `main.swift`, `app/Sources/FreefallClient/Audio.swift`, `ClientSession.swift`, `LiveSupport.swift`, `src/freefall/live/agent.py`, `src/freefall/live/gemini.py` |
| **Active FPS cap & zero idle JPEGs** | Added a clamped active capture rate (default **4 FPS**, clamped **2–5 FPS**). Once the initial frame is sent, unchanged idle screens emit a lightweight timestamp-only `media.frame.meta` heartbeat (`changed_rect: []`) with no JPEG payload. | `app/Sources/FreefallClient/Capture.swift`, `ClientSession.swift`, `src/freefall/server/session.py` |
| **Click-through status overlay** | Added a compact `Listening` / `Thinking` / `Acting` / `Paused` status badge on the existing click-through overlay window (no second window), plus target rings and AX bounding boxes before clicks/drags. | `app/Sources/FreefallClient/UI/BuddyModel.swift`, `DrawOverlay.swift`, `Overlay.swift`, `ClientSession.swift` |
| **Hardware input priority** | Preserves the existing listen-only `CGEventTap`, event tagging, Drive/dry-run pause on physical input, Background mode isolation, and double-Esc emergency stop. | `app/Sources/FreefallClient/InputTap.swift`, `app/Sources/FreefallCore/Safety.swift` |
| **5s hands-free high-risk countdown** | In **Hands-free / Live** mode, high-risk confirmations (send, delete, pay, credentials, quit, close) use a **5-second** countdown that proceeds unless you say **"stop"**, press **Esc**, or click **Cancel**. Normal push-to-talk keeps the existing **10-second** deny-on-timeout default. | `app/Sources/FreefallClient/UI/BuddyModel.swift`, `ClientSession.swift`, `app/Sources/FreefallApp/AppState.swift` |
| **JSON action batch & AX fast path** | Planner replies may be a JSON array of primitives (`click`, `type`, `key`, `scroll`, `move`) executed in order until a high-risk step, pause, or barge-in—while keeping line commands valid. Named targets resolve against the AX tree frame first, falling back to vision coordinates only when no match exists. | `src/freefall/brain/prompt.py`, `src/freefall/commands.py`, `src/freefall/elements.py`, `app/Sources/FreefallClient/AX.swift` |

## Stack & tools used

- **macOS Client (Swift 6, SwiftUI, AppKit):** `ScreenCaptureKit`, `AVFoundation`, `ApplicationServices` (AXUIElement), `CGEventTap`, macOS Keychain, Swift Testing
- **Brain & Planner (Python 3.12):** `asyncio`, WebSockets, HTTPX, Pydantic, Pillow, pure-Python `EnergyVAD`, `pytest`
- **Model provider:** Gemini (REST + Gemini Live WebSocket with `START_OF_ACTIVITY_INTERRUPTS`) — no new SDKs or paid services added

## Fork and install locally (macOS 14+, Apple silicon)

### Prerequisites
- macOS 14 or newer on Apple silicon
- Xcode Command Line Tools (`xcode-select --install`)
- Python 3.12 or 3.13 (or `uv`)
- A Gemini API key (entered in the app UI and stored in your login Keychain)

### 1. Fork and clone

Click **Fork** on GitHub, then clone your fork:

```bash
git clone https://github.com/<your-username>/freefall.git
cd freefall
```

### 2. Build and launch

```bash
make app                      # creates .venv, builds & signs Freefall.app locally
open app/build/Freefall.app   # launches the menu bar app
```

*(Use `make app-debug` for faster debug rebuilds. To install into `/Applications`, copy `app/build/Freefall.app` to `/Applications/Freefall.app`.)*

### 3. First-run setup

1. Open Freefall from the menu bar, choose **Gemini**, paste your API key (saved in macOS Keychain), and accept the disclosure.
2. Grant permissions to **Freefall** in **System Settings → Privacy & Security**:
   - **Screen & System Audio Recording** *(quit & reopen Freefall after enabling)*
   - **Accessibility** *(System & App Protection Override on macOS 27.3+)*
   - **Microphone** *(prompted when enabling Hands-free)*
   - **Input Monitoring** *(if prompted for the listen-only tap)*
3. Toggle **Hands-free** next to **Live** in the menu bar popover.

### 4. Verify

```bash
make doctor
cat ~/Library/Application\ Support/Freefall/readiness.json   # "problems" should be []
```

## Running the tests

```bash
# Python tests (from repo root)
.venv/bin/python -m pytest \
  tests/test_vad_empty_frame.py tests/test_vad_noise_escape.py \
  tests/test_voice_partial_cancel.py tests/test_live_vad_gate.py \
  tests/test_live_duplex.py tests/test_json_batch_parser.py \
  tests/test_elements.py tests/test_commands.py \
  tests/test_gate_floor.py tests/test_stop_before_send.py

# Swift tests (from repo root)
app/scripts/test.sh --filter "EnergyVADTests|FrameGateDriftTests|QuietStreamTests|DrawClientTests|ConfirmPillTests|SafetyTests|PlanningTakeoverTests|AXSearchTests"
```

## License

MIT — same as upstream [`walidboulanouar/freefall`](https://github.com/walidboulanouar/freefall). See [LICENSE](LICENSE).
