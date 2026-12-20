# Dock TickerTape

[Watch Dock TickerTape in action](https://muse.ai/s/dock-tickertape-baepo-hompeiji-xkl74xgxoxqqkxmxm/MvNK5q5lmoSAE3G9UBtJI2PZ9eEe0vVyL83fRo_ybj0)

© 2026 vividii kim · Version 1.0

Runs on free data sources only, without TradingView.
Settings are kept in the existing path
(`~/Library/Application Support/TickerTapeBeta/symbols.json`),
so previous settings are preserved. The default language is English;
existing users keep the language they already chose. Default symbols
and options come from the creator's exported settings file.

## Requirements
- macOS 13 or later (Apple Silicon or Intel)

## Support / About
- Created by vividii kim. © 2026 vividii kim. All rights reserved.
- The support QR code is shown at the bottom of Settings and in About.

## Layout
- `ticker_template.html`: display template (separate file), copied into
  the app bundle's Resources at build time. Edit this file to change
  the display.
- Quote collection (WebSocket + polling + fallback), symbol/source
  mapping, the menu-bar ticker, and connection diagnostics are all
  handled by the Swift quote store. The display (JS) only draws the
  render data Swift pushes to it.

## Launch at Login
Use the menu-bar icon menu > **Launch at Login** to start Dock TickerTape automatically when you log in (macOS 13 or later). Toggle it off in the same menu.

## Install
**DMG (easiest):** download `DockTickerTape_v1.0_macOS.dmg` from
https://github.com/vividiikim/Dock-Ticker-Tape/releases/latest, open it,
and drag **Dock TickerTape.app** onto the **Applications** shortcut.
Then eject the DMG and open the app from Applications.

**First-launch warning:** the app is not notarized by Apple, so macOS may
block the first launch. Try opening it once, then go to **System Settings
→ Privacy & Security** and click **Open Anyway** (one time only). Right-clicking
the app in Applications → **Open** also works.

**Build from source:** double-click `build.command` to build, install into
/Applications, and launch. Requires the Xcode Command Line Tools
(`xcode-select --install`).

**Maintainer — make the DMG:** double-click `package-dmg.command` on a Mac.
It builds a universal binary (Apple Silicon + Intel) when possible,
assembles and ad-hoc signs `Dock TickerTape.app` (including
`MenuIcon.png`, `bmc_qr.png`, and `ticker_template.html`), and creates
`DockTickerTape_v1.0_macOS.dmg` to upload to the GitHub release. Ad-hoc
signing is not notarization, so the first-launch warning still applies.

## Data sources
- Binance / Bybit / OKX: crypto futures and spot
- Upbit: KRW crypto
- Yahoo Finance: stocks, indices, FX, futures, crypto

You can pick a global source in Settings (Auto recommended) or set
one per symbol. In Auto mode the source matching the symbol type is
used, with fallback to another source on failure
(crypto: Binance→Bybit→OKX, stocks etc.: Yahoo).
The small text next to each symbol is the actual source used. Its
color changes by connection state (live/polling/waiting/stale-failed;
defaults green/blue/orange/red) and can be customized in Settings
under "Source Text Colors", with a button to reset just those four
colors (applied on "Save & Apply"). "Connection Diagnostics" shows
per-source state and last update time.

## Symbol editing format
One symbol per line:
```
EXCHANGE:SYMBOL | Name | LogoURL | Source
BINANCE:BTCUSDT.P | BTC.P | https://example.com/btc.png | binance
PYTH:NVDA | NVDA
```
- LogoURL: leave empty for the built-in logo mapping (crypto/stock/
  index/FX logos included). A file path also works
  (e.g. /Users/name/logo.png, ~/logo.png, file://...); local files
  are read by the app and shown as data URIs (2MB max).
- Source: one of auto/binance/bybit/okx/upbit/yahoo; empty follows
  the global setting.
- Logo display can be toggled per section (left/right-top/right-bottom).

## Notes
- Yahoo Finance uses an unofficial endpoint and may be blocked
  intermittently.
- Symbols pinned to a removed source in existing settings are handled
  automatically (stocks etc. use Yahoo).
- Spot/futures: a `.P` suffix means futures (e.g. `BINANCE:BTCUSDT.P`),
  no suffix means spot (e.g. `BINANCE:BTCUSDT`); each connects to its
  own API/WebSocket. Same for Bybit/OKX, and fallback only substitutes
  within the same market. Symbol search can add spot/futures separately.

## External connections
- To fetch quotes, the app connects directly to data providers such
  as Binance / Bybit / OKX / Upbit / Yahoo Finance. A provider can
  see the symbols you query and connection info (e.g. IP address,
  connection time, User-Agent).
- Logos: if a built-in remote logo URL or a remote logo URL you typed
  is used, the display (WebKit) connects to that URL to fetch the
  image, and that server can also see connection info.
- Remote logos are optional. The built-in mapping also uses remote
  URLs, so turn logos off per section to avoid remote connections.
  A local file logo is shown without any external connection.
- Settings and presets are stored only on this Mac and are not sent
  to any server other than the data providers above.

## Presets / settings transfer / refresh & cooldown
- Presets: enter a name in the right column of Settings and save to
  store the full settings (symbols + options, including unsaved
  edits). Saving under the same name asks before overwriting; loading
  applies immediately. Old presets (symbols only) apply symbols only.
  Resetting to defaults keeps presets and language.
- Badge positions can be adjusted per section and per direction
  (surge/drop); the link toggle moves surge/drop positions together.
  Background color and opacity (0=transparent, 1=opaque) are under
  Frame / Brightness.
- Idle badge text: enable it in the Badge group and enter text; when
  no surge/drop badge is shown in a section, the text badge is shown
  instead (a volatility badge takes priority). It follows the
  section badge toggle, badge font size and opacity, uses that
  section's surge badge position, has its own background/text colors,
  and its own blink toggle and blink speed (cycle).
- Binance/Bybit/OKX/Upbit symbol lists for search are cached for
  10 minutes, so repeat searches are fast.
- Export/import settings: export symbols, options, and presets to a
  JSON file and import on another Mac. Logo file paths must exist
  on that Mac too.
- Crypto (Binance/Bybit/OKX/Upbit) streams in real time over
  WebSocket, reconnects automatically, and falls back to polling
  while disconnected.
- Stock refresh interval: 5–300 seconds (default 15), Yahoo only.
  Too short an interval increases the risk of being blocked.
- Alert cooldown: 0 means one alert per threshold crossing. With a
  number, repeat alerts for the same symbol/direction are spaced at
  least that far apart, and staying above the threshold re-alerts
  every cooldown.

Support: [Buy Me a Coffee](https://buymeacoffee.com/vividiikim)<br>
Homepage: https://muse.ai/s/dock-tickertape-baepo-hompeiji-xkl74xgxoxqqkxmxm/MvNK5q5lmoSAE3G9UBtJI2PZ9eEe0vVyL83fRo_ybj0

© 2026 vividii kim. All rights reserved.
