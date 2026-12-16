# Window Switch

A lightweight, native macOS window switcher with live window thumbnails.

- **`Cmd + Tab`** — Switch across all open **windows** (MRU order) with visual thumbnails, covering all displays, Spaces, minimized, and hidden windows.
- **``Cmd + ` ``** — Switch across windows belonging to the **current frontmost app** with visual thumbnails (still displays the panel even when the app has only 1 window).

Built with native **Swift + AppKit / SwiftUI + ScreenCaptureKit** for near-zero invocation latency.

---

## Features

- **Window-Level MRU Switching**: Every window gets its own card ordered by Most Recently Used (MRU), tracked via `NSWorkspace` and `AXObserver`.
- **All Monitors, All Spaces & Minimized Windows**: Shows Space numbers (`S1`, `S2`, …) and status badges (minimized, hidden, full-screen), automatically restoring minimized windows and jumping across Spaces on switch.
- **Fast Cached + Live Thumbnails**: Captures window previews in the background via `ScreenCaptureKit` so the panel appears instantaneously, then refreshes visible windows asynchronously while keeping cached previews for minimized and off-Space windows.
- **Anti-Flicker Show Delay**: Built-in 90 ms show delay (configurable `0–300 ms`) so rapid `Cmd + Tab` taps switch immediately without flashing the overlay.
- **Native Floating Grid Overlay**: Centered on the focused window's display with macOS vibrancy (`NSVisualEffectView`), full-screen Space support, arrow-key grid navigation, mouse click selection, and `Esc` cancel.
- **Menu Bar Utility**: Runs quietly in the menu bar (`LSUIElement`) with Settings for Launch at Login, show delay, card size, max columns, and an excluded-app blacklist.
- **Menu bar and Dock icons** — Choose either icon, both, or neither in **Settings → General**. If both are hidden, open Window Switch again from Spotlight or Finder to access Settings.

---

## Requirements

- **macOS 14.0 (Sonoma) or later**
- **Apple Silicon (`arm64`) & Intel (`x86_64`)** — prebuilt releases ship as a Universal binary

---

## Installation

### Download from GitHub Releases

1. Download the latest `Window-Switch-v*.dmg` (or `.zip`) from the **Releases** page.
2. Drag **Window Switch.app** into your **Applications** folder.
3. **Important — First Launch (Unsigned Open-Source Build)**:
   Because this open-source release is currently ad-hoc signed (not Apple-notarized), macOS Gatekeeper will block the first launch after downloading from the internet. Clear the quarantine flag once:
   ```bash
   xattr -cr "/Applications/Window Switch.app"
   ```
   *(Alternatively, try opening it once, then go to **System Settings → Privacy & Security**, scroll down, and click **Open Anyway**.)*
4. On first launch, follow the **Permissions Guide** to grant:
   - **Accessibility** (`System Settings → Privacy & Security → Accessibility`) — required to intercept `Cmd + Tab` / ``Cmd + ` ``, enumerate windows, and focus/unminimize them.
   - **Screen & System Audio Recording** (`System Settings → Privacy & Security → Screen & System Audio Recording`) — required by `ScreenCaptureKit` to capture window thumbnails.

---

## Keyboard Shortcuts

| Shortcut | Action |
|---|---|
| `Cmd + Tab` | Open / cycle forward through all windows |
| `Cmd + Shift + Tab` | Open / cycle backward through all windows |
| ``Cmd + ` `` | Open / cycle forward through current app's windows |
| ``Cmd + Shift + ` `` | Open / cycle backward through current app's windows |
| `Release Cmd` / `Return` | Switch to the selected window |
| `↑` `↓` `←` `→` | Navigate cards in the grid |
| `Click` | Immediately switch to the clicked window |
| `Esc` | Cancel and close the switcher |

---

## Build from Source

Requires Swift 6.0+ (Xcode or Apple Command Line Tools on macOS 14+):

```bash
# Build, sign, install or replace /Applications/Window Switch.app, and launch it
./scripts/build-app.sh release

# Compile only, without installing or restarting
swift build -c release

# Package public GitHub Release artifacts (.dmg, .zip, SHA256SUMS.txt)
./scripts/package-release.sh
```

Both `debug` and `release` builds via `scripts/build-app.sh` update the same app in `/Applications` and restart it if running. The script requires write access to `/Applications`. The path `build/Window Switch.app` links to that installation. Packaging a public release leaves the installed app untouched.

> **Tip for local developers**: If you rebuild frequently and don't want to re-grant macOS Accessibility/Screen Recording permissions on each build, create a self-signed Code Signing certificate named `Window Switch Local Dev` in Keychain Access. `scripts/build-app.sh` automatically detects and uses it for local builds, while `scripts/package-release.sh` always uses ad-hoc signing (`-`) for public distribution.

---

## License

MIT License — see [LICENSE](LICENSE) for details.
