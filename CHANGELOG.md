# Changelog

## 2.0.1

- The bar icon now shows what closing the lid does right now, the same as the
  top of the panel: a laptop (stays awake) or "zzz" (sleeps). It used to stand
  for both power sources together, so it could show a battery or a plug while
  the panel said "Sleeps".
- New screenshots.

## 2.0.0

- **New panel.** Instead of four modes there are two plain choices, one for
  plugged in and one for on battery: Sleep, Stay awake or Default. The top line
  says what closing the lid does right now, and each choice says what it comes
  to.
- **Sleep works while plugged in again.** Omarchy 4.6 tells logind to ignore
  the lid on external power, which left "Suspend" and "Keep running on battery"
  awake on AC. The plugin now puts the laptop to sleep itself there, never with
  a display connected. The old panel also advised removing that Omarchy file,
  which was wrong; the advice is gone.
- **Stay awake next time**: keep running for one lid close, then back to your
  choices. Also on a right-click of the bar icon. Survives a shell restart.
- **Sleep anyway at** 10%, 20% or 30% battery when it stays awake on battery.
  Starts at 10%; "Never" turns it off.
- **Default** leaves a power source to the system. New installs start with it
  on both, so installing still changes nothing.
- The panel works from the keyboard: arrows or hjkl, Enter, Tab, Esc.
- German, Spanish, French and Simplified Chinese.
- The bar icon shows what the lid does on both power sources, whichever way it
  was decided.
- A refused sleep is shown with the system's reason, and tried again after a
  minute.
- `ctl` gains `ac`, `battery`, `next` and `floor`. `ctl mode` and 1.x settings
  carry over. If 1.x was on "Suspend", closing the lid now sleeps on AC too.
- `ctl status`: `mode` can be `custom`, and `conflict` is now only reported
  where the system would power off or restart. New fields: `ac`, `battery`,
  `batteryFloor`, `batteryPercent`, `lowBattery`, `next`, `sleepDue`,
  `sleepError`.

## 1.2.1

- With Omarchy's lid-close binding present, the plugin no longer takes it on
  trust that the binding locks. A customized binding that does something else
  used to switch the plugin's own lock off, so an undocked laptop could stay
  awake and unlocked with "Lock on lid close" on. Three seconds after an
  undocked close the plugin now asks the lock screen, and locks the session if
  it is still unlocked. The toggle is a real switch again in that case.

## 1.2.0

- Qt 6.12 (Omarchy 4.5 and later) has a `Color` type of its own that can hide
  the shell's palette. The plugin now names the palette as `Commons.Color`.
- **Keep running on AC now suspends on battery, and Keep running on battery
  now holds the lid.** Since 1.0.0 the plugin's "on battery" value was a QML
  property named `onBattery` next to one named `battery`, and QML reads
  `onBattery: ...` as a change handler for `battery`, not as a value. It was
  therefore always false: the AC-only mode kept the machine awake on battery
  (in a bag), the battery-only mode never inhibited, the panel always said
  "On AC" and the battery warning never appeared. The 1.1.0 entry blamed a
  stale USB-C port; that was not the cause. No property name in the plugin
  starts with `on` any more, and the decisions are covered by
  `node tests/policy.test.js`.
- **One policy on every monitor.** The bar builds one copy of each widget per
  monitor, and each copy used to run its own mode, inhibitor and lid watcher:
  a mode picked on one screen left the other copy holding the lid open, every
  new copy (a monitor plugged in) killed the others' inhibitors, and the
  screen could lock twice. The policy now lives in a shell service
  (`Service.qml`); the bar icons are views of it.
- **A shell restart no longer suspends a laptop kept running with the lid
  shut.** The inhibitor used to drop the moment the shell went away, and
  logind suspends a closed lid as soon as nothing inhibits it. `bin/lid-inhibit`
  now releases only when the plugin asks it to; if the shell goes away with the
  lid shut it holds for up to 30 seconds and lets go as soon as the next
  shell's inhibitor is in place. The new shell takes its own lock before
  retiring the old one. With the lid open, or if no shell returns, the stock
  action applies as before.
- The panel and `ctl status` report the inhibitor logind actually granted
  (`inhibiting`), not merely the requested one, and show logind's refusal
  (`lastError`) instead of claiming "keep running" while retrying.
- Lid inhibitors held by others — Omarchy's clamshell inhibitor for USB-C
  displays, a presentation tool — are shown, and count toward what a lid close
  does (`otherLidInhibitors`, `effective`).
- Docked state and logind's policy are polled with the power source and
  re-read when a monitor comes or goes, instead of only when the panel opens.
- Omarchy's own lid lock is recognised on Apple Silicon too, and re-checked
  when Hyprland reloads its config.
- Without Omarchy's lid lock, the plugin polls the lid every second while it
  may have to lock.
- The lock toggle can be set in any mode, and `ctl lock on|off` sets it from a
  script.
- The helper is found next to the plugin wherever it is installed, not at a
  fixed path.
- Unplugging an external display while the lid is shut now locks the screen
  when the machine keeps running. The close itself skipped the lock (docked),
  and without the plugin logind would have suspended and locked at that point.
  This also covers a shell that started with the lid already shut while docked,
  and a display pulled in the moment the lid closed. Headless outputs (wayvnc,
  Sunshine) do not count as docked.
- A shell that hangs rather than dies no longer keeps the lid held forever:
  the shell sends the helper a heartbeat, and 20 seconds of silence count as a
  vanished shell. The helper counts that time in one-second waits rather than
  reading the wall clock, so a suspend or a clock step does not end the lock,
  and it recognises a supervisor the hung shell never reaped as gone.
- "Plugged in" now follows logind alone; a pack reporting "discharging" (some
  firmwares do at a charge limit or on a weak charger) no longer releases the
  lid. With the lid shut, a power-only change must hold for a few seconds
  before the lid is released, since releasing suspends at once.
- The system-config warning is judged on the half a mode leaves to logind
  (battery for the AC mode, AC for the battery mode), not on the power source
  of the moment.
- `block-weak` lid inhibitors from other programs count as holding the lid.
- `ctl status` gains `conflictDetail`: the power half a conflict is in, its
  action and the setting behind it.
- A holder left by an earlier shell is shown, counted, and retired when the
  current mode wants nothing held. Two holders orphaned in quick succession no
  longer take each other for the next shell and both let go.
- The plugin locks on every undocked lid close where it does the locking
  (Omarchy's own lid lock does the same), instead of deciding from a possibly
  stale view of who holds the lid.
- Without an ACPI lid, the lid is polled through logind every second while the
  plugin may have to lock.
- Omarchy's lid lock is recognised only from the binding for this machine's
  own lid switch; Omarchy binds the Apple SMC switch on every machine, which
  would otherwise always look present.

## 1.1.2

- The local-development note in the README linked the wrong way round: it made
  `~/Github/Omarchy/omarchy-laptop-lid` point at the installed plugin, so a
  checkout in the usual place produced a broken link. It now links the checkout
  into the plugins directory, and says to remove the installed copy first.

## 1.1.1

- The inhibitor can no longer outlive the shell. `systemd-inhibit` used to run
  `sleep infinity` directly, so an unclean shell failure left it reparented and
  holding the lid open with nothing on screen; the only cleanup was the next
  shell start. `bin/lid-inhibit` now watches the shell and exits when it goes,
  and `systemd-inhibit`'s own child watches the supervisor, so a SIGKILL of
  either process releases the lock within a second. The lid therefore goes
  back to logind even if the plugin never starts again.

## 1.1.0

- `Keep running on AC` no longer keeps the machine awake after the charger is
  pulled when a USB-C/UCSI port keeps reporting `online=1`. "Plugged in" now
  follows logind's own `OnExternalPower` - the flag logind branches on - and a
  battery that is actually discharging overrides it, so the two halves of a
  per-source mode can no longer contradict the pack.
- The system-policy warning reads logind's live D-Bus properties instead of
  grepping the config files, so it survives a drop-in that was removed without
  reloading logind and it covers every action that is not a sleep: `ignore`,
  `lock`, `poweroff`, `reboot`, `halt`, `kexec`, not only `HandleLidSwitch=ignore`.
- `handle-lid-switch` is re-armed if the inhibitor dies (a logind restart or an
  OOM kill drops the child without touching the policy), instead of staying
  silently released until the mode changes.
- With a dock or an external display the panel says logind is using its docked
  action (`ignore` by default) instead of claiming a lid close will suspend.
- Omarchy 4.5 ships its own `switch:on:Lid Switch` hook
  (`omarchy-system-lid-close`). When it is running the plugin leaves the lock to
  it, so the lock toggle no longer implies it can turn that lock off.
- The first lid sample after a shell restart is a baseline, so restarting the
  shell with the lid shut no longer locks the screen.
- A second mode click while a state write is in flight is queued instead of
  dropped.
- `ctl status` also reports `onExternalPower`, `batteryDischarging`,
  `lidAction`, `docked`, `nativeLidLock` and whether logind answered.

## 1.0.3

- The bar and the panel header show one glyph per mode instead of a single
  laptop icon that turned the bar's urgent red whenever the inhibitor was held.
  "Keep running", "Keep running on AC", "Keep running on battery" and "Suspend"
  are now a laptop, a plug, an outline battery and "zzz", matching their rows.
- The icon no longer uses the active colour at all, so a healthy keep-running
  policy does not read as an alert.
- The tooltip names the mode and its current outcome, so an AC-only policy
  running on battery says "lid close suspends (on battery)".

## 1.0.2

- `ctl status` now reports the live inhibitor process (`inhibiting`) separately
  from what the policy wants (`requested`), and includes `conflict` plus the
  parsed `policy`.
- `ctl mode` validates its argument, accepts any case, and prints an
  `invalid mode:` line instead of silently returning the current mode.
- State writes go through a private temp file and a rename, so a crash or rapid
  clicking cannot leave a truncated `state.json`. A slow state load can no
  longer overwrite a choice made right after the shell starts.
- The system-policy probe uses `systemd-analyze cat-config` and understands
  whitespace plus the `HandleLidSwitchExternalPower`/`Docked` variants. The
  warning now covers the AC and battery modes too, since they also depend on
  logind suspending when the plugin is not inhibiting.
- External-display detection recognizes LVDS and DSI internal panels, so
  lock-on-close is not skipped on non-eDP laptops.
- 0% battery is shown instead of being treated as "no reading".
- The lid poll runs in every mode, so the panel's lid state stays truthful even
  when the plugin is not holding an inhibitor.

## 1.0.1

- Mode rows use outline glyphs (power plug, outline battery, "zzz" sleep) and
  the bar shows the sleep glyph when the lid will suspend, so the icon reads at
  14 px instead of collapsing into a filled blob.
- The lock-on-close row gets the same glyph column as the mode rows and a
  lock/unlock icon that follows the toggle.
- On plugin load, sweep away `systemd-inhibit` processes left behind by a
  crashed shell before starting a new one, so a stale inhibitor cannot silently
  keep a closed lid awake.

## 1.0.0

- Bar widget and panel to choose what closing the lid does: keep running on
  battery and AC, on AC only, on battery only, or stock suspend.
- Implemented with a `handle-lid-switch` logind inhibitor, so no root, no polkit
  prompt, no system config to maintain, and a crash falls back to suspend.
- Per-power-source switching: an "AC only" policy stops inhibiting the moment
  the charger is pulled, without a second action.
- Lock the screen when the lid closes, skipped while an external display is
  connected.
- Warns when a `HandleLidSwitch=ignore` drop-in outranks the plugin.
- `io.github.hominluo.lid.ctl` IPC: `mode <awake|ac|battery|suspend>` and
  `status`, for keybindings and hooks.
- Choice persisted in `~/.local/state/omarchy/lid-policy/state.json`.
