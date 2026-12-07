# Contributing to Omarchy Sleepwalker

Omarchy Sleepwalker is an Omarchy plugin (`io.github.tymurbogach.sleepwalker`).
It adds a "Laptop" indicator to the Omarchy bar. While the indicator is on,
the plugin holds a detached `systemd-inhibit --what=handle-lid-switch:sleep`, so a closed lid
turns the panel off instead of suspending the laptop. It ships as a clone of
the stock Omarchy indicator strip plus one new indicator, not as a separate
bar widget. The contract lives in `docs/SPEC.md` — read it before changing
behavior.

## Commands

There is no build step, package manager or test suite: the plugin is QML plus
bash scripts. After a substantial change, run this verification:

```bash
tests/reap-tests.sh
omarchy plugin validate .
qmllint -I "$OMARCHY_PATH/shell" <changed .qml files>

# from-zero reinstall cycle (clean external files before plugin removal)
if command -v omarchy-sleepwalker >/dev/null; then
  omarchy-sleepwalker remove
else
  omarchy plugin remove io.github.tymurbogach.sleepwalker --yes
  test ! -x ~/.local/bin/omarchy-sleepwalker-uninstall || \
    ~/.local/bin/omarchy-sleepwalker-uninstall
fi
test ! -e ~/.config/omarchy/plugins/io.github.tymurbogach.sleepwalker/
omarchy plugin add . --enable --yes
omarchy restart shell                  # the only reliable QML reload
```

`omarchy plugin add .` clones the committed Git revision. Before a development
cycle with uncommitted runtime changes, copy those files into the installed
plugin directory after `plugin add`, or commit them first.

Use the Qt 6 linter, `/usr/lib/qt6/bin/qmllint`. On Arch, `/usr/bin/qmllint` is
Qt 5 and exits 255 without output. Put a `qs` link to `$OMARCHY_PATH/shell` in a
scratch directory and add that directory with `-I`, so the `qs.*` imports resolve.

Then verify a cold start by hand: the bar renders, a click toggles the
indicator, a lid close behaves, `omarchy plugin list --json` shows the plugin,
and disable, enable, restart and remove all work cleanly.

For fast local iteration without a full reinstall, copy the repository into
`~/.config/omarchy/plugins/io.github.tymurbogach.sleepwalker/`. Then run
`omarchy shell shell rescanPlugins` and `omarchy restart shell`.

After an Omarchy update, refresh the clone of the stock indicators:

```sh
./install.sh --sync-stock
```

## Architecture

Three moving parts, one shared state directory, no polling:

- **`Service.qml`** (entry point `service`, `IpcHandler` target
  `sleepwalker`) monitors the lid-inhibit block and the toggle state. It
  launches `systemd-inhibit --what=handle-lid-switch:sleep … sleep infinity`
  detached via `setsid` exactly when the toggle is on and logind shows no
  block. There is no systemd unit, so `omarchy plugin add` alone is
  a working install. `runWrite` and `writerBusy` serialize the writes, so a
  fast second toggle waits in a queue instead of racing a second bash call
  over the same state files. Detached means a shell reload, crash or update
  never drops the block on a lid-closed laptop: the grandchild reparents to
  init and survives. The wrapper takes a `flock` on the state directory while
  it launches, so the CLI and the Service cannot start two blocks at once.
  `lid off`, `doctor` and `uninstall.sh` reap it
  through the PID and private token written by the inhibitor wrapper, because
  a restart alone never kills it. The reaper verifies the exact argv and token
  before it signals a process.
- **`Indicators.qml`** (entry point `barWidget`) is a clone of the stock
  Omarchy indicator strip (`$OMARCHY_PATH/shell/plugins/bar/widgets/Indicators.qml`).
  `install.sh --sync-stock` regenerates it with two documented patches (see
  the header comment of the file): a fix for the relative import path and
  `Laptop` added to `defaultIndicatorEntries`. The clone keeps the stock
  `ShellIpc` target `omarchy.indicators`, so refresh requests reach its
  indicators.
  **Never hand-edit this file.** Always regenerate it.
- **`indicators/Laptop.qml`** is the new indicator. Left-click changes the
  lid-ignore state. Right-click changes the lock-on-close state. It binds to
  `Service.qml` through `bar.shell.serviceFor("io.github.tymurbogach.sleepwalker")`
  when that is available. When the service is unreachable, it falls back to
  the bundled CLI (`bin/omarchy-sleepwalker`, resolved relative to the plugin,
  never through `PATH`) plus a 30 s poll.
  `indicators/Dnd.qml` keeps the left-click DND action and calls the
  separate Notification Controls plugin on right-click. `--sync-stock` leaves it
  untouched. NightLight, RemoteSession and StayAwake use the Sleepwalker IPC
  bridge. Dictation follows Voxtype directly. PasswordlessLogin,
  PasswordlessSudo, Reminder and ScreenRecording are stock copies; refresh
  those through `--sync-stock`.
- **`bin/omarchy-sleepwalker`** is the user-facing CLI (`status`,
  `lid on|off|toggle`, `lock on|off|toggle`, `doctor`). It reads and writes
  the same state files as `Service.qml` and `Laptop.qml`, so all three views
  of the toggle always agree.
- **`bin/omarchy-system-lid-close`** is a shim installed to `~/.local/bin`,
  which comes before `/usr/share/omarchy/bin` on `PATH`. By default and on
  explicit lock ON it delegates 1:1 to the stock script (lock + clamshell),
  whether Working is on or off. Only an explicit opt-out (`lock-off`
  without `lid-lock`) skips the lock but still reconciles the displays
  through the stock clamshell script. The suspend-time lock is covered
  separately: `lock off` stops `omarchy-sleep-lock.service` (user unit) so
  suspend wakes unlocked, `lock on` starts it again.

State lives only under `~/.local/state/omarchy/toggles/`. The file
`sleepwalker` (preferred) or `lid-ignore` (legacy, read-only) means that the
toggle is on. The file `lid-lock` means explicit lock ON, `lock-off` means
explicit lock OFF; neither means default ON (stock, fail closed). The
plugin reads only whether a file exists, never its content: `touch` and
`rm -f`.

`install.sh` and `uninstall.sh` also carry substantial legacy migration logic:
the old plugin id `io.github.tymurbogach.lid`, pre-0.2.0 systemd inhibit
units, pre-0.2.0 derived-clone plugin folders and pre-0.2.0 separate
bar-widget layout entries. When you change install or uninstall, keep this
migration path. Real installs still hit it, so do not assume a clean slate.

`install.sh` also pins `switch:on:Lid Switch` to the shim by absolute path
in a marked block in `~/.config/hypr/bindings.lua`, and `uninstall.sh`
removes exactly that block. The pin exists because bare command names resolve
by `PATH`, and systemd-unit exec contexts order `/usr/share/omarchy/bin`
before `~/.local/bin`: without it the stock lid-close script can win and lock
the session despite the toggle. Never touch outside the marked block; manual
user edits elsewhere in the file always survive install and uninstall.

## Conventions

- Everything (code, docs, commits) is English.
- No symlinks anywhere in the repository (`omarchy plugin validate` rejects
  them).
- No agent instruction files in the repository (`CLAUDE.md`, `AGENTS.md` and
  the like). The complete checkout becomes the plugin payload, and the
  marketplace review rejects files that steer coding agents. Contributor
  notes live here, in `docs/`.
- Zero residue on the clean path: `omarchy-sleepwalker remove` runs the
  installed uninstaller, then calls `omarchy plugin remove`. Direct
  `omarchy plugin remove` cannot execute an uninstall hook. Run the remaining
  `~/.local/bin/omarchy-sleepwalker-uninstall` after that direct removal.
  The uninstaller leaves no owned files, caches or stray `shell.json` entries
  behind, and removes only files that it can verify as its own (see the
  `ours()` check in `uninstall.sh`). Safety backups
  (`*.bak.*` beside the edited file) are capped at the newest 3 by
  `prune_backups` in both scripts.
- Commits: English, imperative, one concern per commit, authored by the
  maintainer. No tool bylines or `Co-Authored-By` lines for tools.
