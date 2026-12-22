# Laptop Lid

An Omarchy shell plugin that decides what closing the laptop lid does, from the
bar: keep running, keep running only on AC, keep running only on battery, or
suspend normally.

![panel](docs/panel.png)

## Why this exists

The obvious way to keep a laptop awake with the lid shut is a `logind` drop-in:

```ini
# /etc/systemd/logind.conf.d/something.conf
[Login]
HandleLidSwitch=ignore
```

That is a system file, so every change needs root and a reload of logind. It
is also one-way: with `ignore` set there is no way back to suspend without
editing root files again.

`logind` asks inhibitors before it acts, so this plugin holds a
`handle-lid-switch` inhibitor instead (`bin/lid-inhibit` wraps
`systemd-inhibit --what=handle-lid-switch --mode=block`). No privileges,
instant toggling, and nothing outside your home directory is touched.

The inhibitor belongs to the shell. If the shell goes away with the lid open,
the lock goes at once. With the lid shut it is kept for up to 30 seconds so
that a shell restart does not suspend a machine you deliberately left running;
the next shell takes over the moment its own inhibitor is in place. If no
shell comes back, the lid returns to the stock behaviour instead of leaving a
laptop cooking in a bag. A shell that is still running but frozen counts as
gone: it sends the helper a heartbeat, and 20 seconds of silence end it the
same way.

## Modes

| Mode | On AC | On battery |
| --- | --- | --- |
| Keep running | awake | awake |
| Keep running on AC | awake | suspend |
| Keep running on battery | suspend | awake |
| Suspend | suspend | suspend |

The first three are opt-in. Out of the box the plugin is in **Suspend**, exactly
logind's default (`HandleLidSwitch=suspend`), so merely installing it changes
nothing until a mode is picked. "Suspend" here means whatever logind's
`HandleLidSwitch=` does — by default plain `suspend` (sleep-to-RAM, `s2idle` on
modern laptops), the same as `systemctl suspend`.

"Plugged in" is whatever logind says (`OnExternalPower`, the flag logind itself
branches on when it picks the lid action), so the plugin and logind never
disagree about which half of a mode applies. UPower is only the fallback when
logind cannot be asked. With the lid shut, a change of power source has to hold
for a few seconds before the plugin lets go, because letting go suspends at once.

When logind is docked or sees an external display it uses
`HandleLidSwitchDocked` (default `ignore`) rather than the action above, so a
lid close keeps running in every mode. The panel says so instead of pretending
the machine will sleep. It also warns when a logind drop-in keeps the lid from
sleeping in the half of a mode that is left to logind — on battery for
**Keep running on AC**, plugged in for **Keep running on battery**. It also names anyone else holding a lid inhibitor —
Omarchy's own clamshell inhibitor for USB-C displays logind does not count, a
presentation tool — because while one is held a lid close does nothing,
whatever the mode here says.

The panel reports what is actually in force. "Keep running" means logind has
granted the inhibitor; until it has, the panel says the mode is selected but
not yet held, and shows logind's answer if it refused.

The bar glyph is the chosen mode's glyph, the same one its row uses in the
panel: a laptop for **Keep running**, a plug for **Keep running on AC**, a
battery for **Keep running on battery**, and a "zzz" symbol for **Suspend**.
Colour carries no meaning — the bar's active colour is the urgent red, which
made a healthy "keep running" look like a fault and still left three of the four
modes looking identical. The tooltip names the mode and what it does on the
current power source, so "Keep running on AC" on battery reads as suspending.

## Lock on lid close

An inhibitor blocks `logind`'s whole lid action, including the lock-before-suspend
that Omarchy normally gets. Left alone, an awake closed lid would unlock on
open, so the plugin watches the lid itself and runs `omarchy system lock` as it
closes — except while an external display is connected (anything that is not
an internal eDP, LVDS or DSI output), because then closing the lid is docking,
not walking away. The toggle is in the panel.

Omarchy 4.5 already binds the lid switch to `omarchy-system-lid-close`, which
locks the same way and independently of any inhibitor. When the binding for
this machine's own switch is present the plugin recognises it (re-checked
whenever Hyprland reloads its config) and lets Omarchy lock first. It does not
assume the binding locks, because a customized one may do something else: three
seconds after an undocked close it asks the lock screen, and locks the session
itself if it is still unlocked. The toggle controls that check.

A docked close that skipped the lock is not forgotten: if the display is
unplugged while the lid is still shut and the machine keeps running, the
plugin locks then — also when the shell started with the lid already shut at a
desk. Headless outputs (screen sharing, streaming) do not count as a display. Without the plugin, logind would suspend at that point and
the sleep hook would lock; with the lid held awake, nothing else would.

The lid switch is read from `/proc/acpi/button/lid/*/state`. procfs never
raises file-change events, so it is polled: every second while the plugin may
have to lock, every three seconds otherwise. Without an ACPI lid, logind's
`LidClosed` stands in. The first sample after a shell restart is a baseline,
so restarting the shell with the lid already shut does not lock the screen.

## One policy on every monitor

The bar builds one copy of each widget per monitor, so the bar icon owns
nothing: the mode, the inhibitor and the lid watcher live in a single shell
service (`Service.qml`) that every copy reads. A mode picked on any screen is
the mode on all of them, and there is only ever one inhibitor.

## Requirements

- A laptop lid switch: ACPI (`/proc/acpi/button/lid/*/state`), or one logind
  reads.
- `systemd-inhibit` and `busctl` (systemd), `hyprctl` (Hyprland), `jq`, and the
  `omarchy` CLI (for `omarchy system lock`) — all already on Omarchy.
- **A lid action that actually sleeps.** The panel warns when logind's live
  policy makes a lid close do something else — `ignore`, `lock`, `poweroff`,
  `reboot`, `halt`, `kexec` — because that outranks the plugin and breaks the
  modes that rely on suspending. Remove the drop-in and
  `sudo systemctl reload systemd-logind` if this plugin replaced a manual fix.

## Install

```bash
omarchy plugin add https://github.com/hominluo/omarchy-laptop-lid --enable
```

or, for local development, point a checkout at the plugins directory (remove
the installed copy first, or the link path is taken):

```bash
rm -rf ~/.config/omarchy/plugins/io.github.hominluo.lid
ln -s ~/Github/Omarchy/omarchy-laptop-lid ~/.config/omarchy/plugins/io.github.hominluo.lid
omarchy restart shell
```

The plugin stores its choice in
`~/.local/state/omarchy/lid-policy/state.json` and re-applies it at shell start.

## Scripting

```bash
omarchy-shell io.github.hominluo.lid.ctl status
omarchy-shell io.github.hominluo.lid.ctl mode battery
omarchy-shell io.github.hominluo.lid.ctl lock off
```

`mode` accepts `awake`, `ac`, `battery` and `suspend` (case-insensitive) and
prints the resulting mode. `lock` accepts `on` and `off`. An unknown value
prints an `invalid ...` line and leaves the saved choice untouched.

`status` returns JSON. The useful fields:

- `requested` — what the policy wants; `inhibiting` — whether logind has
  actually granted the inhibitor; `lastError` — its refusal, if any.
- `effective` — what a lid close does right now: `keep`, or logind's action.
- `onBattery`, `onExternalPower`, `batteryDischarging` — the inputs behind the
  per-source modes.
- `lidAction` and `lidActionSource` — what logind would do with no inhibitor
  on the current power source, and which setting decided it; `docked`.
- `conflict` — whether logind's settings keep a lid close from sleeping in a
  power half the mode leaves to logind (not necessarily the current one);
  `conflictDetail` — that half's action, the setting behind it, and
  `externalPower`.
- `otherLidInhibitors` — lid inhibitors held by anyone else.
- `nativeLidLock`, `lidClosed`, `policy` (the raw values logind reports).

## Files

| File | Purpose |
| --- | --- |
| `manifest.json` | Plugin manifest: a `service` and a `bar-widget` entry point |
| `Service.qml` | The single owner: saved mode, inhibitor, lid watcher, logind state, `ctl` |
| `Panel.qml` | The bar icon and panel, one per monitor, all reading the service |
| `Policy.js` | The decisions as plain functions |
| `bin/lid-inhibit` | Holds, releases and hands over the logind inhibitor |
| `bin/native-lid-lock` | Whether Omarchy itself locks on lid close |
| `tests/policy.test.js` | `node tests/policy.test.js` |

## Uninstall

`omarchy plugin remove io.github.hominluo.lid`. Stock lid behaviour returns by
itself — nothing outside your config was ever touched.

## License

MIT
