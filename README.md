<p align="center">
  <img src="docs/screenshots/notch-claude.png" width="544" alt="Claude usage in the Notcher notch">
</p>

<h1 align="center">Notcher</h1>

<p align="center">
  A notch for every display — showing your Claude usage or what's playing — and rounded corners to match macOS.
</p>

<p align="center">
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-black">
  <img alt="Swift 6" src="https://img.shields.io/badge/Swift-6-orange">
  <img alt="MIT" src="https://img.shields.io/badge/license-MIT-blue">
</p>

Notcher is a menu bar app that draws a MacBook-style notch at the top of any screen, including external monitors that don't have one, and puts something useful in it. It can also round the square corners of your displays with the same curve macOS uses for windows.

## Modules

### Claude Stats
Your claude.ai usage limits, read from the same data the claude.ai usage page uses:

- **Session**, **weekly**, and **per-model** limits, each with a percentage, a fill bar, and time until reset. Colours follow the severity Claude itself reports, so the notch agrees with claude.ai.
- A pacing arrow showing whether you're burning through a window faster or slower than an even spread.
- **Usage credits** spent this month, shown only once there is spend, plus a locally recorded month-by-month history (the API only reports the current month).
- This week's usage by product (Claude Code, Chats, Cowork…).
- Two independent instances, so you can put one on each display.

Sign in with your claude.ai `sessionKey` cookie. It's kept in the macOS Keychain, and a rejected request never deletes it — Claude occasionally answers a valid key with a 401/403, and Notcher just backs off and retries.

> Claude's usage endpoint isn't a public, documented API. It reports percentages, reset times and credit spend; it does **not** expose token counts.

### Music
The current Apple Music track with album artwork.

### Corner Radius
Rounds the physical corners of each display with small overlays. Defaults to the exact window corner radius macOS is using, read at runtime (16pt on macOS 26), drawn with the same continuous "squircle" curve.

## Screenshots

<table>
  <tr>
    <td align="center"><img src="docs/screenshots/menu.png" width="280" alt="Module list"><br><sub>Every module with a live status line</sub></td>
    <td align="center"><img src="docs/screenshots/claude-settings.png" width="280" alt="Claude Stats settings"><br><sub>Per-module settings slide in</sub></td>
    <td align="center"><img src="docs/screenshots/app-settings.png" width="280" alt="App settings"><br><sub>Open at login, pointer hiding, logs</sub></td>
  </tr>
</table>

The menu is a fixed size and pages slide within it, so nothing jumps as you move around. Screenshots are rendered by the app itself (`Notcher --export-screenshots <dir>`), so they show real data.

## Behaviour

- **One notch per display.** Turning on a notch module on an occupied display moves the other one out of the way.
- **Passive overlays.** The notch and corners never intercept clicks.
- **Pointer hides behind them**, the way a real notch occludes it. Can be switched off.
- **Steady through sleep, wake, and monitor changes.** One coordinator owns all display and power notifications, debounces them, and modules only touch a window when something actually changed.
- **Content-sized notch.** The Claude notch grows or shrinks to fit what it's showing, with equal margins on both ends.
- **Open at login** from the app settings page.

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

## Architecture

```
Notcher/
├── App/        AppDelegate, ModuleRegistry, menu bar icon
├── Core/       DisplayCoordinator, Module base classes, notch window and
│               shapes, CursorConcealer, SystemAppearance, logging
├── Modules/
│   ├── ClaudeStats/
│   ├── MusicNotch/
│   └── CornerRadius/
└── UI/         Fixed-size menu with sliding pages, shared controls
```

Every module implements one idempotent `reconcile(topology, suspended:)`. Display changes, wake, settings edits and toggles all flow through the registry into that single path, so windows are resized or moved in place rather than torn down and rebuilt.

Logs go to `~/Library/Logs/Notcher/notcher.log`.

## Support

If this is useful to you, you can support my work on [GitHub Sponsors](https://github.com/sponsors/coalsi) or [Ko-fi](https://ko-fi.com/coreysilvia).

## License

MIT — see [LICENSE](LICENSE).
