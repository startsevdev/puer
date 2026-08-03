<p align="center">
  <img src="docs/icon.png" alt="Puer" width="128">
</p>

<h1 align="center">Puer</h1>

<p align="center">
  <b>Close the lid. Let it keep working.</b><br>
  A tiny menu bar app that keeps your Mac — and your AI agents — awake with the lid shut, then lets it rest on your schedule.
</p>

<p align="center">
  <img src="docs/menu.svg" alt="Puer menu bar" width="360">
</p>

---

## Your Mac shouldn't quit just because you closed the lid

You kicked off a coding agent and walked away. Claude is mid-research, your build is still running, a long download is halfway done — and the moment you shut the screen, macOS pulls the plug on all of it.

Puer keeps your Mac running with the lid closed, so your agent finishes the job while you're at lunch. Then it sleeps when *you* decide — not the instant the hinge clicks shut.

Made for the people who leave an AI agent running and just want to *trust* it'll still be working when they open the lid.

## How it works

- **Lid open** → your Mac never sleeps. The display still dims like always.
- **Lid closed** → it keeps working, then sleeps after a delay you choose.
- **Done for the day?** → pick **Off** and everything goes back to normal.

That's it. No sessions to start, no timers to babysit.

## One setting. That's the whole app.

Click the bowl and answer one question — *how long should the Mac keep going after I close the lid?*

- **Off — sleep as usual** — Puer stands down and macOS behaves exactly as it did before you installed it.
- **15 minutes … 12 hours** — close the lid, walk away, and your Mac winds down on its own.
- **Never sleep** — stay up with the lid shut until you say otherwise.

One list, one tick, and nothing else in the menu — no status line, no caption, no switch to contradict the timer. Picking a delay turns Puer on; picking *Off* turns it off. The same list is in the app window, which also shows the live status and the countdown when the lid is shut.

## Why Puer

- **Set it once.** It just runs. There's nothing to manage.
- **Battery-safe by design.** Your Mac doesn't stay awake forever in your bag — it sleeps on the timer you set, on battery or plugged in.
- **Featherweight.** A single menu bar icon. No dashboards, no accounts, no noise.
- **Free and open.** Built for Apple Silicon.

## Install

Requires an Apple Silicon Mac.

```bash
git clone https://github.com/startsevdev/puer.git
cd puer
sudo ./install.sh      # background service
./build-menubar.sh     # the menu bar app
```

The Puer icon appears in your menu bar. You're done.

## Uninstall

```bash
cd puer
sudo ./uninstall.sh
```

Your Mac goes right back to its normal sleep behavior.

---

<details>
<summary><b>Under the hood</b></summary>

Puer is two small pieces:

- **A background service** (`launchd` daemon) that watches the lid state via `ioreg AppleClamshellState` and toggles the system `pmset disablesleep` flag accordingly. While the lid is open — or closed for less than your chosen limit — sleep is held off. When the limit is reached, it releases the flag and sleeps. `disablesleep` is the one mechanism that holds off lid-close sleep even on battery, which is why everything is built around it.
- **A menu bar app** (Swift / AppKit) that shows status and talks to the service through small flag files in `/Users/Shared`. It keeps a Dock icon on purpose: when the menu bar is full macOS has nowhere to put the cup, and a menu-bar-only app would then be unreachable — the window is always there.

| File | Purpose |
|---|---|
| `puer-daemon.sh` | the background service |
| `com.puer.daemon.plist` | `launchd` definition (runs as root) |
| `menubar/main.swift` | the menu bar app |
| `icon/PuerIcon.swift`, `icon/tea*.png` | the artwork: `tea.png` is the app icon and the menu-bar glyph, `tea-off.png` the outlined one shown while Puer is off |
| `install.sh` / `uninstall.sh` | set up / remove the service |
| `build-menubar.sh` | compile and install the app (renders the icon too) |
| `tests/test-daemon.sh` | drives the daemon through its states with stubbed `pmset`/`ioreg` |
| `tests/test-menu.sh` | asserts the menu shows one choice, correctly ticked |

The app icon is generated, not a checked-in image: `./icon/make-icon.sh` composes `icon/tea.png` in cream over a Claude-orange squircle and writes every size in the iconset. Drop in a different `tea.png` and re-run it.

In the menu bar the same bowl is a template image — solid while Puer is holding the Mac awake, and `tea-off.png`'s outline while it isn't. Both PNGs share one canvas with the bowl on the same coordinates, so the item doesn't shift or resize when the state changes.

Default sleep delay lives in `puer-daemon.sh` (`DEFAULT_LIMIT`), or just pick it from the menu.

Logs: `tail -f /var/log/puer.log`

</details>

## License

MIT
