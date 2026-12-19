<p align="center">
  <img src="docs/screenshots/notch.png" width="720" alt="The Notcher notch showing Claude and Codex usage, memory and running jobs">
</p>

<h1 align="center">Notcher</h1>

<p align="center">
  A notch for every display, a dock to match, and rounded screen corners — one menu bar app.
</p>

<p align="center">
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-black">
  <img alt="Swift 6" src="https://img.shields.io/badge/Swift-6-orange">
  <img alt="MIT" src="https://img.shields.io/badge/license-MIT-blue">
</p>

Notcher draws a MacBook-style notch at the top of any screen, including external monitors that don't have one, and fills it with widgets. It can replace Apple's Dock with one cut from the same shape, and round the square corners of your displays with the curve macOS uses for windows.

Everything is set per display: each monitor has its own widgets, sizes and switches, and the menu opened on a monitor controls that monitor.

## Modules

### Claude
Your claude.ai usage limits, read from the same data the claude.ai usage page uses:

- **Session**, **weekly** and **per-model** limits, each with a percentage, a fill bar and the time until reset. Colours follow the severity Claude itself reports, so the notch agrees with claude.ai.
- A pacing arrow showing whether you're burning through a window faster or slower than an even spread.
- **Usage credits** spent this month, shown only once there is spend, plus a locally recorded month-by-month history (the API only reports the current month).
- This week's usage by product (Claude Code, Chats, Cowork…).

Sign in with your claude.ai `sessionKey` cookie. It's kept in the macOS Keychain, and a rejected request never deletes it — Claude occasionally answers a valid key with a 401/403, and Notcher just backs off and retries.

> Claude's usage endpoint isn't a public, documented API. It reports percentages, reset times and credit spend; it does **not** expose token counts.

### Codex
Your ChatGPT Codex usage limits, beside Claude's and drawn the same way: a percentage, a fill bar, a pacing arrow and the time until reset, for the weekly limit and, on plans that have one, the 5-hour limit.

There is nothing to sign in to. Codex writes the state of your limits into its session files under `~/.codex/sessions` after every reply, and Notcher reads those records — only those lines, never your conversations and never Codex's sign-in file — without contacting OpenAI. The numbers are therefore as fresh as Codex's last reply on this Mac: use on another device shows up after the next one here.

### Memory
Memory in use, swap, disk space, the apps using the most memory, and the local AI jobs running on this Mac (ComfyUI, Ollama, llama.cpp, MLX, training and voice tools). Each job shows whether it is working or idle and for how long, with a **Stop** button — two clicks, "Stop" then "Sure?" — and a button that opens the job's own page.

### Music
The current Apple Music track with album artwork.

### Corner Radius
Rounds the physical corners of each display with small overlays. Defaults to the exact window corner radius macOS is using, read at runtime, drawn with the same continuous curve.

### Dock
A dock in the notch's shape along the bottom of the screen, in place of Apple's.

<p align="center">
  <img src="docs/screenshots/dock-full.png" width="720" alt="The dock, Full style"><br>
  <img src="docs/screenshots/dock-slim.png" width="720" alt="The dock, Slim style">
</p>

- **Full** shows whole icons; **Slim** sinks them into the bottom edge of the screen and lifts the one under the pointer.
- Your pinned apps (copied from Apple's Dock the first time), running apps, and the Trash. Drag to reorder, drag an app on to keep it, drag one off to remove it. Right-click for the usual app actions.
- An optional **info block** after the Trash: now playing, clock, CPU, memory, Wi-Fi or Ethernet, and network speed. Each column can be switched off; clicking one acts on it.
- Optional auto-hide; push the pointer against the bottom of the screen to bring it back.
- One dock: switched on for several displays, it moves to whichever one you rest the pointer at the bottom of.

Apple's Dock is kept out of sight while this one is on, and put back exactly as it was when the module is switched off, when Notcher quits, and if Notcher crashes. Only a Notcher that is killed outright (`kill -9`, Force Quit) leaves it hidden; it comes back when Notcher next runs with the dock off, or with `Notcher --restore-dock`.

## The menu

<table>
  <tr>
    <td align="center"><img src="docs/screenshots/menu.png" width="280" alt="Module list"><br><sub>Every module with a live status line</sub></td>
    <td align="center"><img src="docs/screenshots/dock-settings.png" width="280" alt="Dock settings"><br><sub>Per-module settings slide in</sub></td>
    <td align="center"><img src="docs/screenshots/app-settings.png" width="280" alt="App settings"><br><sub>Notch size, pointer, open at login, logs</sub></td>
  </tr>
</table>

The menu is a fixed size and pages slide within it, so nothing jumps as you move around. Screenshots are rendered by the app itself (`Notcher --export-screenshots <dir>`), so they show real data.

## Behaviour

- **One notch per display**, holding that display's widgets side by side and sized to fit them. Four sizes.
- **Out of the way.** The notch and corners pass clicks through, and the notch turns see-through under the pointer so you can read what it covers. Only the buttons inside it take clicks.
- **Pointer hides behind the corners**, the way a real notch occludes it. Can be switched off.
- **Steady through sleep, wake and monitor changes.** One coordinator owns all display and power notifications, debounces them, and modules only touch a window when something actually changed.
- **Open at login** from the app settings page.

## Permissions

macOS asks for these the first time each is needed; Notcher works without the ones you decline.

| Asked for | Used by | Why |
| --- | --- | --- |
| Keychain | Claude | Stores your session key |
| Automation — Music | Music, the dock's now-playing column | Reads the current track and artwork |
| Location | The dock's connection column | macOS only reveals the Wi-Fi network's name to apps with location access. Notcher never reads your location. |

## Requirements

- macOS 14 or later
- Xcode 16 or later (Swift 6, strict concurrency)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)

## Build

```bash
brew install xcodegen
xcodegen generate
xcodebuild -project Notcher.xcodeproj -scheme Notcher -configuration Release build
```

Builds are ad-hoc signed by default, so no Apple Developer account is needed. To sign with your own identity — which stops macOS asking for Keychain access again after every rebuild — create `Signing.local.xcconfig` (git-ignored) next to `Signing.xcconfig`:

```
CODE_SIGN_STYLE = Manual
DEVELOPMENT_TEAM = YOURTEAMID
CODE_SIGN_IDENTITY = Apple Development: Your Name (XXXXXXXXXX)
```

## Test

```bash
xcodebuild test -project Notcher.xcodeproj -scheme Notcher
```

The tests compile the app's own sources into their bundle rather than loading the app, so running them never launches Notcher or touches its settings, your Keychain, or Apple's Dock.

## Architecture

```
Notcher/
├── App/        AppDelegate, menu bar icon, screenshot export
├── Core/       DisplayCoordinator, ModuleRegistry, Module base classes, the
│               notch host and window, pointer tracking, per-display
│               settings, logging
├── Modules/
│   ├── ClaudeStats/
│   ├── Codex/
│   ├── Memory/
│   ├── MusicNotch/
│   ├── CornerRadius/
│   └── Dock/
├── Services/   Now playing, shared by the Music widget and the dock
└── UI/         Fixed-size menu with sliding pages, shared controls, the
                usage-limit column Claude and Codex both draw
NotcherTests/   Unit tests (Swift Testing)
```

Every module implements one idempotent `reconcile(topology, suspended:)`. Display changes, wake, settings edits and toggles all flow through the registry into that single path, so windows are resized or moved in place rather than torn down and rebuilt. Notch widgets are hosted by one notch window per display; the dock and the corners own their windows.

Command-line flags: `--export-screenshots <dir>` renders the notch, the dock and every menu page to PNGs; `--restore-dock` quits Notcher if it is running, puts Apple's Dock back and exits; `--register-login-item` turns on Open at Login and exits.

Logs go to `~/Library/Logs/Notcher/notcher.log`.

## Support

If this is useful to you, you can support my work on [GitHub Sponsors](https://github.com/sponsors/coalsi) or [Ko-fi](https://ko-fi.com/coreysilvia).

## License

MIT — see [LICENSE](LICENSE).
