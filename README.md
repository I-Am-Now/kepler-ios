<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="Kepler iOS App Icon" />
</p>

<h1 align="center">Kepler iOS</h1>

<p align="center">
  <strong>An unofficial native SwiftUI iOS client and private Mac bridge for Google Antigravity CLI (<code>agy</code>) over Tailscale.</strong>
</p>

<p align="center">
  <em>Unofficial community project, not affiliated with or endorsed by Google.</em><br/>
  Zero third-party dependencies in Swift or Python. Decoupled background runs that survive iPhone screen locks and 5G handoffs.
</p>

---

## Why This Exists

Google Antigravity (`agy`) is an incredible agentic engineering CLI on macOS, but when you step away from your desk, browser-based remote sessions drop on mobile Safari.

**Kepler iOS** gives you an honest-to-God native SwiftUI iPhone and iPad app connected privately to your own Mac over **Tailscale Serve**, so you can browse any local project, resume any Antigravity session, watch live tool calls stream in real time, and lock your phone while long multi-step coding tasks finish on your Mac.

## Features

- **Photo, Camera, File, and Clipboard Attachments (v2.1):** Attach up to 10 photos, camera captures, screenshots, clipboard images, PDFs, or documents (up to 25 MB each) straight from your iPhone. Uploads privately over Tailscale (`POST/GET /api/uploads`), renders cached inline thumbnails with pinch-to-zoom lightbox previews in chat, and automatically scopes `agy` with `--add-dir` so your agent can inspect them immediately.
- **Decoupled Run Engine (`bridge/server.py`):** Runs `agy -p --output-format stream-json` independently of your iPhone's HTTP socket (`POST /api/runs`, `GET /api/runs/<id>`, `GET /api/runs/<id>/events?after=<seq>`).
- **Auto-Reconnect and Local Session Cache:** Lock your phone, answer a call, or switch from Wi-Fi to 5G. Your Mac keeps working, local drafts and chat transcripts persist across app restarts, and the iOS app catches up seamlessly via snapshot + sequenced SSE replay.
- **Live Tool Activity Timeline:** Expandable live progress bar inside chat showing elapsed time, step count, and real tool activity (`Reading ChatView.swift`, `Running tests`, `Editing server.py`).
- **Rich Native Markdown + Copyable Code Cards:** Renders prose cleanly alongside scrollable monospace code cards with 1-tap Copy and haptics.
- **Project and Session Continuity:** Browse local `~/Projects`, `~/Agents`, and `~/Code` directories, pin favorite repos, and resume sessions in their remembered working directory.
- **Model and Execution Mode Controls:** Switch models (`Gemini 4 Neon`, `Gemini 4 Carbon`, `Gemini 3.8 Flash`), toggle `Standard` / `Plan Only` / `Accept Edits`, and keep `--sandbox` on by default.
- **Zero Dependencies:** Pure Python 3 standard library on macOS + pure SwiftUI / Foundation / Security Keychain on iOS 18+.

## Architecture

```text
iPhone / iPad (Native SwiftUI App)
   |  HTTPS + Bearer Token (stored in iOS Keychain)
   v
Tailscale Serve (tailnet-only private TLS on port 8788)
   |  http://127.0.0.1:8788 (loopback only)
   v
Mac Bridge (bridge/server.py via macOS LaunchAgent)
   |  Decoupled RunManager + Resumable SSE Event Log
   v
Google Antigravity CLI (agy -p --output-format stream-json)
```

## 5-Minute Quickstart

### Prerequisites

- macOS with **Google Antigravity CLI** (`agy`) installed and signed in
- **Tailscale** signed in on both your Mac and iPhone
- **Xcode** (16+ / iOS 18 SDK) and [`xcodegen`](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

### 1. Start the Mac Bridge

```bash
git clone https://github.com/I-Am-Now/kepler-ios.git
cd kepler-ios
./scripts/install-bridge.sh
```

Expose the loopback bridge privately to your Tailnet (never use `tailscale funnel`):

```bash
tailscale serve --bg --https=8788 http://127.0.0.1:8788
```

### 2. Build and Install the iOS App

```bash
cd ios
xcodegen generate
open Kepler.xcodeproj
```

1. In Xcode, select the **Kepler** target -> **Signing & Capabilities**.
2. Choose your Apple Developer Team and set a unique Bundle Identifier (for example `com.yourname.kepler`).
3. Select your iPhone and hit **Run** (`Cmd+R`).

### 3. Pair Your iPhone

Copy your generated Bearer token on your Mac without printing it:

```bash
pbcopy < ~/.config/kepler-bridge/token
```

On your iPhone:

1. Turn **Tailscale** on.
2. Open **Kepler** -> **Settings**.
3. Enter your Mac's Tailscale Serve URL (`https://<your-mac>.<your-tailnet>.ts.net:8788`).
4. Tap **Paste** in the Bearer Token field (Universal Clipboard pastes directly from your Mac) and it will auto-test and sync!

## Security

See [SECURITY.md](SECURITY.md). In short:

- Loopback-only (`127.0.0.1:8788`), tailnet-only TLS, constant-time 32-byte Bearer auth stored in iOS Keychain.
- Workspace traversal protection keeps every run inside `$HOME`.
- Never expose port `8788` to the public internet.

## Running Tests

Bridge unit tests (6 tests covering auth, workspace guards, file uploads and attachment scoping, decoupled runs, and resumable SSE replay):

```bash
python3 -m unittest discover -s bridge -v
```

iOS unit tests (10 tests covering byte-level SSE frame parsing, tool activity events, health decoding, Markdown code block splitting, session caching, image preparation, and attachment caching):

```bash
xcodebuild test -project ios/Kepler.xcodeproj -scheme Kepler -destination 'platform=iOS Simulator,name=iPhone 16 Pro'
```

## License and Disclaimer

Released under the [MIT License](LICENSE). This is an independent, community-built self-hosted client and is not affiliated with or endorsed by Google.

---

Built by **George Csakvary** at **I Am Now Inc.**
