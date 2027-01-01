# Laptop Lid

An Omarchy shell plugin that decides what closing the laptop lid does, from
the bar. You choose once for when it is plugged in and once for when it is on
battery.

![The panel, set to sleep on both power sources, and to stay awake on battery](preview.png)

## What you can choose

For each power source:

- **Sleep**: lock and go to sleep.
- **Stay awake**: keep running with the lid shut.
- **Default**: leave it to the system. A fresh install uses this for both, so
  nothing changes until you pick something.

Two more settings:

- **Sleep anyway at** 10%, 20% or 30% battery, so a laptop left awake does not
  run flat. It starts at 10%.
- **Stay awake next time** keeps it running for one lid close, then goes back
  to your choices. Right-clicking the bar icon does the same.

With a display connected, closing the lid never puts the laptop to sleep while
it is plugged in, unless the system itself is set to. The panel always says
what will really happen:

| Stay awake next time | With a display connected |
| --- | --- |
| ![Panel with Stay awake next time switched on](docs/next.png) | ![Panel saying it stays awake while a display is connected](docs/display.png) |

The bar icon shows what closing the lid does right now, the same as the top of
the panel. It changes when you pick something and when you plug in or unplug:

| Icon | Closing the lid now |
| --- | --- |
| <img src="docs/bar-sleeps.png" width="48" alt="zzz"> | Puts it to sleep |
| <img src="docs/bar-awake.png" width="48" alt="laptop"> | Keeps it awake |

In the panel, the arrow keys or `hjkl` move, Enter picks, Esc closes.

## Install

```bash
omarchy plugin add https://github.com/hominluo/omarchy-laptop-lid --enable
```

It needs nothing that Omarchy does not already have.

## How it works

No root, no password prompt and no system files.

- **Staying awake** holds a `handle-lid-switch` inhibitor, which logind asks
  before it acts on the lid (`bin/lid-inhibit`). If the shell restarts with the
  lid shut, the inhibitor is kept for up to 30 seconds until the new shell
  takes over. If the shell is gone or frozen, the lid goes back to normal.
- **Sleeping** is normally done by logind. Omarchy 4.6 tells logind to ignore
  the lid on external power, so there the plugin asks for the sleep itself
  (`bin/lid-sleep`), after checking that the lid is shut and no display is
  connected. If a display is unplugged with the lid already shut, it waits a
  minute first. A program that blocks sleep is respected, and the panel says
  so.
- **Locking** is done by Omarchy's own lid binding where there is one. Three
  seconds after the lid closes the plugin checks that the screen really is
  locked, and locks it if not. Nothing is locked while a display is connected.
  If that display is unplugged with the lid shut, it locks then.

If your system is set to power off or restart on a lid close, the plugin leaves
that alone and the panel tells you which setting it is.

## Scripting

```bash
omarchy-shell io.github.hominluo.lid.ctl ac sleep        # sleep, awake, system
omarchy-shell io.github.hominluo.lid.ctl battery awake
omarchy-shell io.github.hominluo.lid.ctl next on
omarchy-shell io.github.hominluo.lid.ctl floor 20        # off, 10, 20, 30
omarchy-shell io.github.hominluo.lid.ctl lock off
omarchy-shell io.github.hominluo.lid.ctl status
```

The 1.x command still works and sets both at once: `mode` with `awake`, `ac`,
`battery`, `suspend` or `system`. `status` prints JSON; `effective` is what
closing the lid does right now.

Your choices are kept in `~/.local/state/omarchy/lid-policy/state.json`.

## Languages

English, German, Spanish, French and Simplified Chinese, following Omarchy's
language. Each is one file in `i18n/`, and corrections are welcome.

## Development

`node tests/policy.test.js` checks the decisions in `Policy.js` and the
translations. `Service.qml` holds all state, once for the whole shell;
`Panel.qml` is the view, once per monitor.

## Uninstall

`omarchy plugin remove io.github.hominluo.lid`. The lid goes back to the
system's own behaviour.

## License

MIT
