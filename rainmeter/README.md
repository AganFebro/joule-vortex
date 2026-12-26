# Joule Glass Card — Rainmeter Skin (Variant B)

An iOS 26 Liquid Glass desktop battery card powered by **Joule** (`%LOCALAPPDATA%\Joule\status.json`), with real Windows 11 rounded frosted backdrop blur via the bundled `JouleGlassBlur.dll` plugin.

## Features

- **Real Windows 11 Liquid Glass blur**: Bundles a native 64-bit Rainmeter plugin (`Plugins/64bit/JouleGlassBlur.dll`, built from [plugin/JouleGlassBlur.cpp](plugin/JouleGlassBlur.cpp)) using `Windows.UI.Composition` `HostBackdropBrush` + anti-aliased `28 px` rounded-rectangle clipping—the same technique Joule itself uses in `BlurUnderlay.cs`.
- **Zero hardware polling**: Reads Joule's atomic `status.json` snapshot every 2 seconds and skips redraws when nothing changed.
- **Dynamic height**: Automatically adapts from 1 to 6 connected devices (and shows a clean waiting state when none are connected).
- **Joule visual tokens**: Ember amber (`#FFC21F`), full lime (`#C8E05A`), low-battery coral (`#FF99A4`), fading ember progress bars, and 3-segment bars for XInput controllers.
- **Interactive actions**:
  - Click the circular **Refresh** button to trigger `Joule.exe --refresh` on demand (no flashing console window).
  - Click any device row or **Open Joule ↗** to open Joule's panel near the tray.

## Install

1. **Double-click** `JouleGlass.rmskin` in this folder (installs both the skin and the 64-bit `JouleGlassBlur.dll` plugin automatically).
2. Run the updated build of **Joule** (`out\joule\Joule.exe` or `dotnet run --project src\BatteryTray`) so it writes `%LOCALAPPDATA%\Joule\status.json` and handles `--refresh`.
3. Load **`JouleGlass\Card.ini`** in Rainmeter.

## Customize

Edit `JouleGlass\@Resources\Variables.inc` to adjust:
- `BlurOpacity` (`1` = full Windows 11 frosted backdrop blur, `0` = off) and `BlurRadius` (default `28`)
- `GlassBase` (tinted glass overlay opacity, default `16,20,28,128`)
- `MaxDevices` (1–6)
- `UseTestChannel=1` if you run `JouleTeste` instead of `Joule`
- `JouleExeFallback` if Joule is installed in a custom path
