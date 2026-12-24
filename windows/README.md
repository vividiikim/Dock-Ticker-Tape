# Dock TickerTape Beta — PC (Windows) version

© 2026 vividii kim · Version 1.0

The Mac v1.0 version (Native/WebView, identical settings) ported to
Windows (Tauri) with the same features, except menu-bar items. A three-section ticker tape appears at taskbar height at
the top of the screen by default (Bottom/Top selectable in
Settings), and the system tray offers Settings /
Refresh / Launch at Login / About / Quit. Click-through is on, so it does not get in
the way of using the desktop. The default language is English;
existing users keep the language they already chose. Default symbols
and options come from the exported settings file.

## Launch at Login
Use the system tray icon menu > **Launch at Login** (a check mark
shows when it is on) to start Dock TickerTape Beta automatically
when you log in to Windows. Toggle it off in the same menu. This
registers directly in the per-user registry Run key (no admin, no
Settings page), so it also works on Windows 10 editions where the
startup-apps settings are blocked. If you move the portable `.exe` to another
folder, toggle it off and on once so the new location is registered.

## Same as the Mac version

- Free sources only: Binance / Bybit / OKX / Upbit real-time
  WebSocket + Yahoo Finance polling (max 4 concurrent requests,
  backoff retry)
- Spot/futures separation: `.P` symbols use futures, others use spot
  APIs/WebSockets
- Search & add symbols (all sources, spot/futures separately,
  10-minute search-list cache)
- Layout modes (Default / Large Text / Two-Line, applied live) and
  ticker position (Bottom / Top, applied live, in the Layout Mode
  section); left two-line / big-logo layouts; per-section logo,
  source, size, gap, speed, position, and length
- Low-End Optimization (applied live, no save needed): per-section
  frame rate 30/60 fps, remove text shadow, remove brightness
  filter, price updates 2/sec or 5/sec, opaque background, stop
  badge blinking. Checked/selected = lower resource use, except
  stop-badge-blinking, which is unchecked by default so badges blink.
- Settings window: drag the divider between the two columns to
  resize them (double-click resets); the width is remembered.
- Volatility alerts: per-ticker/per-badge thresholds, blink, hold
  time, colors, section background/border, smooth alternation,
  Windows notification + sound, alert cooldown
- Surge/drop badges (per-direction position, linking, colors) +
  idle text badge (text, colors, blink). Badge font size, opacity
  and blink speed apply live as you type; other badge options apply
  on Save & Apply.
- Source text colors by connection state + connection diagnostics
- Presets (full symbols + options, save to current preset,
  overwrite confirmation)
- Export/import settings — same format as the Mac `symbols.json`,
  so settings exported on Mac import here and vice versa
- English/Korean, reset to defaults (confirmation dialog; presets
  and language are kept)
- Custom logos: URL or local file path
  (e.g. `C:\Users\name\Pictures\btc.png`, png/jpg/gif/webp/svg,
  2MB max)

## Different from the Mac version

- No menu-bar ticker or menu-bar settings at all.
  (The `menu*` values in the settings file are preserved only so a
  Mac settings file round-trips without losing them.)
- Still labeled Beta: not yet verified on a real Windows PC.
- The strip reserves its screen edge as a Windows AppBar (like the
  taskbar itself): maximized windows stop at the ticker instead of
  sliding underneath it. Changing the height or the top/bottom
  position re-reserves exactly the new size/edge, and quitting
  gives the space back.
- Height adjustment is relative to the taskbar, not the Dock.
  Dragging the taskbar taller or upward does not stretch or lift
  the ticker with it: the strip stays anchored to the empty space
  at the bottom of the screen, below the taskbar.
- Settings are stored in this PC's app storage (localStorage).

## External connections

- Data providers (Binance/Bybit/OKX/Upbit/Yahoo) can see the symbols
  you query and connection info (IP, connection time, User-Agent).
- The display (WebView2) connects to remote logo URLs, and those
  servers can also see connection info. The built-in logo mapping
  also uses remote URLs.
- Remote logos are optional. Turn logos off per section to avoid
  them; local file logos are shown without external connections.
- Settings and presets are stored only on this PC.

## Build (on a Windows PC)

1. Install Rust: https://rustup.rs
2. Install Microsoft C++ Build Tools (Visual Studio Installer,
   "Desktop development with C++" workload)
3. In this folder:
   ```
   cargo install tauri-cli --version "^2"
   cd src-tauri
   cargo tauri build
   ```
4. The installer (.msi/.exe) appears in
   `src-tauri/target/release/bundle/`. To just run it, launch
   `src-tauri/target/release/dock-tickertape.exe`.

For development, use `cargo tauri dev`.

## Support / About
- The support QR code is shown at the bottom of the right-hand Settings column and in About.

Support: [Buy Me a Coffee](https://buymeacoffee.com/vividiikim)<br>
Homepage: https://muse.ai/s/dock-tickertape-baepo-hompeiji-xkl74xgxoxqqkxmxm/MvNK5q5lmoSAE3G9UBtJI2PZ9eEe0vVyL83fRo_ybj0

© 2026 vividii kim. All rights reserved.
