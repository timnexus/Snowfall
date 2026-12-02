<p align="center"><img src="docs/icon.png" width="128" alt="Snowfall app icon"></p>

# Snowfall

**For Mac only** (macOS 14 Sonoma or newer). There is no Windows, Linux, iPhone or iPad version.

Snow for your Mac desktop. It falls behind your windows, piles up on top of them, and slides off when you
drag or shake them. A little snowplow clears the snowbank at the bottom of the screen, and you can build
snowmen with the mouse.

![Snowfall on a MacBook: snow on the windows, a snowman on a window and one on the snowbank, and the snowplow at work](docs/preview.jpg)

*An illustrated desktop. The snow, snowmen and snowplow are drawn by the app itself.*

## Requirements

- A Mac with macOS 14 Sonoma or newer
- Apple silicon or Intel (the app is universal)
- No special permissions. Snowfall doesn't ask for Screen Recording or Accessibility access.

## Install

1. Download **Snowfall-Installer.pkg** from the [latest release](../../releases/latest).
2. Open it. macOS will block it the first time, because Snowfall is not signed with an Apple Developer ID
   or notarized. Click **Done**.
3. Open **System Settings → Privacy & Security**, scroll down, and click **Open Anyway**.
4. Follow the installer. It puts Snowfall in Applications and opens it.

Then look for the Christmas tree in the menu bar. If you would rather not run an unsigned installer,
[build it yourself](#build-from-source).

**Uninstall:** quit Snowfall from the menu bar and drag it from Applications to the Trash.

## What it does

- **Snow on your desktop.** Most flakes fall behind your windows and keep falling below them. Some settle on
  window tops.
- **Snow over apps, if you want it.** A slider sets how much falls in front of your windows. The menu bar
  always stays clear.
- **Sand-like snow.** A gentle drag carries the snow along. Harder moves make it slide, break into heavy
  clumps, and drop to the bottom.
- **Snowbank and snowplow.** Snow collects along the bottom up to a height you choose, then a plow drives
  across and clears it.
- **Play with the snow.** Hold the mouse button on snow and drag to brush it away. Keep dragging to roll a
  snowball. Put one ball on another to make a snowman; a hard shake or the plow knocks it down.
- **Melt on pause.** Pausing melts everything away over 5 seconds.
- **Easy on the battery.** Drops to 15 fps in Low Power Mode, or on battery at 20% or less. With the snow
  paused and melted it stops animating and frees most of its graphics memory.

## Menu

| Item | What it does |
|---|---|
| Pause Snow / Let It Snow | Melts everything and stops, or starts again |
| Call the Snowplow | Sends the plow now |
| Shake Snow Off Windows | Drops the snow from every window |
| Melt All Snow | Melts the snow that has settled |
| Settings… | Opens the settings below |
| Quit Snowfall | Quits |

## Settings

| Section | Options |
|---|---|
| Snowfall | Let it snow, amount, flake size, fall speed, wind, gusty wind |
| Layering | Snow over apps (0–100%), keep the snowbank and plow on top of apps |
| Windows | Snow settles on windows, max snow on windows, shake sensitivity, pile-up speed |
| Bottom of the screen | Snowbank height limit, send the snowplow when it gets deep |
| Play | Play with snow using the mouse |
| General | All displays, 15 fps when the battery is low, open at login, reset to defaults |

While **Play with snow** is on, a click that lands right on snow goes to the snow instead of the app behind
it. That can include the bottom edge of Dock icons when the snowbank covers them.

## Privacy

Snowfall reads the position and size of on-screen windows so the snow can land on them. It does not read
window titles or contents, has no network code, and saves only its own settings.

## Build from source

You only need the Xcode Command Line Tools (`xcode-select --install`).

```bash
./build.sh
```

This creates `dist/Snowfall.app` and `dist/Snowfall Installer.pkg`.

| File | Contents |
|---|---|
| `Sources/Simulation.swift` | Snow, piles, snowplow, snowballs and melting |
| `Sources/Renderer.swift` | Metal drawing and shaders |
| `Sources/WindowTracker.swift` | Where windows are and how they move |
| `Sources/AppDelegate.swift` | Menu, snow layer, frame loop, mouse |
| `Sources/Settings.swift`, `SettingsView.swift` | Saved settings and the Settings window |
| `Sources/Power.swift` | Low Power Mode and battery level |
| `Sources/Art.swift` | Icon, menu bar tree and snowplow, all drawn in code |
| `Sources/DebugHarness.swift` | Scripted test scenes, development builds only (`-D SNOWFALL_DEV`) |
| `pkg/` | Installer screens and scripts |

## Known limits

- Not signed or notarized, so macOS warns on first open.
- More than one display, Open at login, pausing behind full-screen apps, and a real Low Power Mode switch
  have not been tested yet.
- There are no automated unit tests. Features were checked with scripted scenes and rendered snapshots.

## License

[MIT](LICENSE)
