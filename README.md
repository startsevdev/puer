<h1 align="center">Puer</h1>

<p align="center">
  <b>Close the lid. Keep working.</b><br>
  A tiny menu bar app that keeps your Mac awake — and lets it rest on your schedule.
</p>

<p align="center">
  <img src="docs/menu.svg" alt="Puer menu bar" width="360">
</p>

---

## Your Mac shouldn't quit just because you closed the lid

Downloads that need to finish. A build that's still running. A server, a sync, a render — all of it killed the moment you shut the screen.

Puer keeps your Mac running with the lid closed, then lets it sleep when *you* decide — not the instant the hinge clicks shut.

## How it works

- **Lid open** → your Mac never sleeps. The display still dims like always.
- **Lid closed** → it keeps working, then sleeps after a delay you choose.
- **Done for the day?** → flip one switch and everything goes back to normal.

That's it. No sessions to start, no timers to babysit.

## One switch. One setting.

Everything lives in the menu bar:

- **Keep awake** — the only toggle you'll touch. On means stay awake; off means sleep like stock macOS.
- **Sleep after lid closes** — pick your window: 15 minutes to 4 hours. Close the lid, walk away, and your Mac winds down on its own.

A glance at the icon tells you the rest — open and awake, or closed with a live countdown to sleep.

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
- **A menu bar app** (Swift / AppKit, `LSUIElement`) that shows status and talks to the service through small flag files in `/Users/Shared`.

| File | Purpose |
|---|---|
| `puer-daemon.sh` | the background service |
| `com.puer.daemon.plist` | `launchd` definition (runs as root) |
| `menubar/main.swift` | the menu bar app |
| `install.sh` / `uninstall.sh` | set up / remove the service |
| `build-menubar.sh` | compile and install the app |

Default sleep delay lives in `puer-daemon.sh` (`DEFAULT_LIMIT`), or just pick it from the menu.

Logs: `tail -f /var/log/puer.log`

</details>

## License

MIT
