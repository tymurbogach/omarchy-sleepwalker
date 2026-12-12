# Omarchy Sleepwalker

Close your laptop and keep working. One click, no suspend, lock optional.

![Sleepwalker: close the lid and keep working, with the owl Laptop indicator in the Omarchy bar](preview.png)

Listed on the [Omarchy plugin marketplace](https://plugins.omarchy.org/plugin.html?id=io.github.tymurbogach.sleepwalker).

Needs: Omarchy 4.6 · a laptop with a lid switch (does nothing on desktops) ·
`jq` recommended, not required.

## Controls

> **Right-click Laptop: switch Lock 🔒 ON or OFF.** Working does not change.

| Input | Action |
|---|---|
| **Left-click Laptop** | Switch Working ON or OFF. |
| **Right-click Laptop** | Switch Lock 🔒 ON or OFF. When ON, opening the lid requires your password. |
| **Left-click notifications** | Switch ordinary notification silencing (DND) ON or OFF. |
| **Right-click notifications** | Switch Omarchy crash alerts ON or OFF when Notification Controls is installed. |
| **Right-click Stay Awake** | Pick the screensaver. The play button shows it now. |

The screensaver menu always offers Omarchy's random effects. It adds a row for
each rain plugin that is installed:

| Row | Plugin |
|---|---|
| Matrix rain (terminal) | Omarchy Rain (not public yet) |
| Matrix rain (GPU) | [Enter the Matrix](https://github.com/tymurbogach/omarchy-enter-the-matrix-theme) |

The menu writes the choice to `~/.local/state/omarchy/screensaver-rain`. A
pointer movement closes a preview, so keep the mouse still after you press play.

## Install

```sh
omarchy plugin add https://github.com/tymurbogach/omarchy-sleepwalker.git --enable --yes
~/.config/omarchy/plugins/io.github.tymurbogach.sleepwalker/install.sh
omarchy-sleepwalker lid on
```

- Always pass `--yes`: the entry inherits the stock strip slot.
- The setup script adds the CLI, lid-close shim, and pinned lid binding.
- Everything lives inside `$HOME`: no sudo, no system service.

For the notification indicator's right-click crash alert action, install the
separate [Notification Controls plugin](https://github.com/tymurbogach/omarchy-notifications-toggle).

The final command enables Working. Close the lid: the panel goes off and work
continues.

## What it does

Sleepwalker adds a **Laptop** indicator to Omarchy's bar. It shows an owl 🦉. When it is on,
downloads, builds, servers, and SSH sessions continue with the lid closed.
The block is detached from the shell, so reloads, updates and crashes never
suspend a lid-closed laptop. While Working is on, sleep is blocked too —
turn it off to suspend manually.

| Working | Lock 🔒 | Result when you close the lid |
|---|---|---|
| **ON** | **OFF** | Panel off. Work continues without a lid-triggered lock. Idle can still lock. |
| **ON** | **ON** | Panel off and locked. Work continues. Opening the lid requires your password. |
| **OFF** | **OFF** | Suspends without a suspend-triggered lock. Idle can still lock. |
| **OFF** | **ON** | Suspends locked (stock). Opening the lid requires your password. |

Lock defaults to **ON** (stock behavior). Right-click the Laptop indicator
(or `omarchy-sleepwalker lock off`) for an explicit opt-out; right-click
again (or `lock on`) to return to stock.

No separate widget, no oversized icon: Sleepwalker **is** Omarchy's
indicator strip with a Laptop entry — same size, same dim-when-off, same
hover-reveal as the other indicators.

With the separate Notification Controls plugin installed, the notifications
indicator also controls crash alerts with a right-click.

Sleepwalker checks Omarchy indicator states every five seconds while enabled.
This keeps external changes visible in the bar.
Omarchy stores that setting in `~/.local/state/omarchy/toggles/crash-capture-off`.
Notification Controls runs `omarchy toggle crash capture`, which starts or
stops the user crash watcher. The two click actions remain independent.

Lock applies in both modes and defaults to **ON** (stock behavior). `lock off`
records an explicit opt-out: it stops `omarchy-sleep-lock.service` (user
unit) so any suspend — lid, menu, or power button — wakes unlocked;
`lock on` returns to stock and starts it again.
It does not change hibernate, idle, or screensaver policy. Omarchy can still
lock the session after its idle timeout, including while the lid is closed.

Upgrading from 0.4.x: that version treated a missing flag as OFF, so an
explicit 0.4.x opt-out becomes default ON after this update (fail closed).
Right-click once (or `lock off`) to opt out again.

Upgrading from 0.5.5: `lid on` could start two lid blocks, and `lid off`
removed only one. After the update, run `omarchy-sleepwalker lid off`. If
`systemd-inhibit --list` still shows Omarchy Sleepwalker, stop the old block,
then run `lid on` again:

```sh
pkill -fx 'systemd-inhibit --what=handle-lid-switch:sleep --who=Omarchy Sleepwalker --why=Keep working lid closed sleep infinity'
```

## Commands

| Command | What it does |
|---|---|
| `omarchy-sleepwalker lid on` | Keep working with the lid closed. |
| `omarchy-sleepwalker lid off` | Return to stock suspend. |
| `omarchy-sleepwalker lid toggle` | Flip the lid setting. |
| `omarchy-sleepwalker lock on` | Lock on close and suspend, in both modes. |
| `omarchy-sleepwalker lock off` | Close and suspend without locking. |
| `omarchy-sleepwalker status` | Show lid, inhibitor, and lock state. |
| `omarchy-sleepwalker doctor` | Reconcile the toggle and inhibitor. |

The lid setting persists across reboots. Do not put the laptop in a bag while
it is on. Run `omarchy-sleepwalker lid off` before you move it.

## Configure

Keep Laptop visible when it is inactive:

```sh
omarchy bar set io.github.tymurbogach.sleepwalker alwaysShow true
```

For `items`, edit `~/.config/omarchy/shell.json` directly. The installer
ensures `Laptop` is present and never changes your order.

## Update

After an Omarchy update, refresh the copied stock indicators:

```sh
~/.config/omarchy/plugins/io.github.tymurbogach.sleepwalker/install.sh --sync-stock
```

After a plugin update, run:

```sh
omarchy plugin update io.github.tymurbogach.sleepwalker --yes
~/.config/omarchy/plugins/io.github.tymurbogach.sleepwalker/install.sh
```

## Remove

When you disable or remove the plugin, it releases its sleep inhibitor and
starts the stock suspend lock again. Your lid and lock choices stay saved.
The lid-close shim also behaves as stock while the plugin is off. The `lid on`
command saves your choice, but starts no inhibitor until you enable the plugin.

```sh
omarchy-sleepwalker remove
```

This clean path removes the plugin, command, inhibitor wrapper, lid-close
shim, binding block, and state files. Lid close then returns to stock suspend.

If setup ran first and you remove the plugin directly, use this recovery path:

```sh
omarchy plugin remove io.github.tymurbogach.sleepwalker --yes
~/.local/bin/omarchy-sleepwalker-uninstall
```

## Troubleshooting

- **No owl icon.** Run the setup script, then `omarchy restart shell`.
- **The lid still suspends.** Run `omarchy-sleepwalker doctor`.
- **The laptop locks unexpectedly.** Run `omarchy-sleepwalker lock off`.

Technical details: [SPEC.md](docs/SPEC.md). Contributor workflow:
[CONTRIBUTING.md](docs/CONTRIBUTING.md).

## License

MIT — see [LICENSE](LICENSE).
