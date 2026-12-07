import QtQuick
import Quickshell
import Quickshell.Io

// Sleepwalker service — monitors the lid-close inhibitor and the toggle state.
//
// Single source of truth is files under ~/.local/state/omarchy/toggles/:
//   sleepwalker  presence = keep working with the lid closed (preferred)
//   lid-ignore   presence = same, legacy name (read, never written)
//   lid-lock     presence = explicit lock ON
//   lock-off     presence = explicit lock OFF
//
// Effective lock defaults to ON (stock): only lock-off without lid-lock
// means OFF. Neither file (fresh install) is default ON — fail closed.
// Lock OFF additionally stops omarchy-sleep-lock.service (user unit) so any
// suspend wakes unlocked; lock ON starts it again. The shim
// (bin/omarchy-system-lid-close) already skips the immediate lid-close lock
// on explicit opt-out; the service sync covers the PrepareForSleep path,
// which calls the absolute stock path and cannot be shadowed.
//
// The inhibitor is detached (`setsid systemd-inhibit --what=handle-lid-switch:sleep
// … sleep infinity`). The Service and the CLI only launch and reap it; neither
// owns it as a child, so shell reloads, crashes and updates never drop the
// block on a lid-closed laptop. `omarchy plugin add` alone is a working
// install. The bar indicator (indicators/Laptop.qml, same plugin)
// binds to lidOn/lockOnLid reactively; the bundled CLI edits the same files
// for terminal use, so all three always agree.
//
// Omarchy has no disable or uninstall hook. When the shell destroys this
// Service, a detached release script restores stock suspend behavior if the
// plugin is disabled or removed.

Item {
  id: root
  visible: false

  // Injected by omarchy-shell for every service plugin.
  property var shell: null

  readonly property string home: Quickshell.env("HOME")
  readonly property string togglesDir: home + "/.local/state/omarchy/toggles"
  readonly property string lidToggle: togglesDir + "/sleepwalker"
  readonly property string lidToggleLegacy: togglesDir + "/lid-ignore"
  readonly property string lockToggle: togglesDir + "/lid-lock"
  readonly property string lockOffToggle: togglesDir + "/lock-off"
  readonly property string inhibitor: Qt.resolvedUrl("bin/omarchy-sleepwalker-inhibit").toString().replace("file://", "")

  // Read at load: `plugin remove` deletes the checkout right after the unload.
  property string releaseScript: ""
  FileView { id: releaseFile; path: root.inhibitor; blockLoading: true; printErrors: false }

  property bool lidOn: false
  property bool lockOnLid: false
  property bool stateLoaded: false
  property bool inhibitActive: false
  readonly property string inhibitorToken: String(Date.now()) + "-" + String(Math.random()).replace(".", "")

  // Omarchy exposes these services through IPC to third-party widgets.
  // Poll every five seconds to reflect changes made outside this plugin.
  property bool nightlightOn: false
  property bool dndOn: false
  property bool stayAwake: false
  property bool remoteSession: false

  property bool indicatorRefreshPending: false
  function refreshIndicatorStates() {
    if (indicatorProbe.running || indicatorAction.running) {
      indicatorRefreshPending = true
      return
    }
    indicatorRefreshPending = false
    indicatorProbe.running = true
  }

  function toggleIndicator(target) {
    if (indicatorAction.running || ["nightlight", "notifications", "idle"].indexOf(target) < 0) return
    indicatorAction.command = ["omarchy-shell", target, target === "notifications" ? "toggleDnd" : "toggle"]
    indicatorAction.running = true
  }

  Timer { interval: 5000; repeat: true; running: true; triggeredOnStart: true; onTriggered: root.refreshIndicatorStates() }
  Process {
    id: indicatorProbe
    command: ["bash", "-c", 'omarchy-shell nightlight status; omarchy-shell notifications isDnd; omarchy-shell idle status; if pgrep -x -u "$UID" gliff-server >/dev/null; then echo remote-on; else echo remote-off; fi']
    onExited: {
      if (root.indicatorRefreshPending) Qt.callLater(root.refreshIndicatorStates)
    }
    stdout: SplitParser {
      onRead: function(line) {
        var text = String(line).trim()
        if (text === "remote-on" || text === "remote-off") root.remoteSession = text === "remote-on"
        else if (text === "on" || text === "off") root.dndOn = text === "on"
        else {
          try {
            var data = JSON.parse(text)
            if (typeof data.stayAwake === "boolean") root.stayAwake = data.stayAwake
            else if (typeof data.enabled === "boolean") root.nightlightOn = data.enabled
          } catch (error) { console.warn("Sleepwalker: invalid indicator status", text) }
        }
      }
    }
  }
  Process {
    id: indicatorAction
    onExited: function(code) {
      if (code !== 0) console.warn("Sleepwalker: indicator action failed", code)
      Qt.callLater(root.refreshIndicatorStates)
    }
  }

  function shQuote(path) {
    return "'" + String(path).split("'").join("'\"'\"'") + "'"
  }

  function refresh() {
    if (probe.running) {
      pendingRefresh = true
      return
    }
    probe.running = true
  }
  property bool pendingRefresh: false

  // Writer is serial with an overflow queue: toggles arriving while one is
  // in flight wait their turn instead of racing bash invocations over the
  // same files. Commands are absolute per file, so draining in order stays
  // correct across lid/lock interleaves.
  property bool writerBusy: false
  property var pendingWrites: []

  function runWrite(command) {
    if (writerBusy) {
      pendingWrites.push(command)
      return
    }
    writerBusy = true
    writer.command = ["bash", "-c", command]
    writer.running = true
  }

  function setLid(desired) {
    var on = desired === true
    // Optimistic: the indicator flips without waiting for disk.
    lidOn = on
    var cmd = "mkdir -p " + shQuote(root.togglesDir) + "; "
    if (on) cmd += "touch " + shQuote(root.lidToggle) + "; rm -f " + shQuote(root.lidToggleLegacy)
    else cmd += "rm -f " + shQuote(root.lidToggle) + " " + shQuote(root.lidToggleLegacy)
    runWrite(cmd)
    // The inhibitor is detached: launch on ON at once, reap on OFF.
    // Never owned as a child, so reloads cannot drop it mid-close.
    if (on) root.ensureInhibit()
    else if (reapProc.running !== true) reapProc.running = true
  }

  function toggleLid() {
    setLid(!(lidOn === true))
  }

  function setLock(desired) {
    var on = desired === true
    lockOnLid = on
    var cmd = "mkdir -p " + shQuote(root.togglesDir) + "; "
    // Pair write: exactly one of the two files exists afterwards, so a
    // crash between the two commands still resolves fail-closed or to the
    // previous explicit state, never to an ambiguous one.
    cmd += on ? "touch " + shQuote(root.lockToggle) + "; rm -f " + shQuote(root.lockOffToggle)
               : "touch " + shQuote(root.lockOffToggle) + "; rm -f " + shQuote(root.lockToggle)
    // Keep the suspend-time lock in step: stopped = wake unlocked.
    // Best-effort; a missing systemctl or service never fails the toggle.
    cmd += on ? "; systemctl --user start omarchy-sleep-lock.service >/dev/null 2>&1 || true"
               : "; systemctl --user stop omarchy-sleep-lock.service >/dev/null 2>&1 || true"
    runWrite(cmd)
  }

  function statusJson() {
    return JSON.stringify({
      active: lidOn === true,
      inhibitActive: inhibitActive === true,
      lockOnLid: lockOnLid === true
    })
  }

  // Detached ensure: launch only when the toggle wants it and logind shows
  // no block yet. Idempotent across reloads — never stacks duplicates.
  function ensureInhibit() {
    if (ensureProc.running === true) return
    ensureProc.running = true
  }

  Component.onDestruction: {
    if (releaseScript)
      Quickshell.execDetached(["bash", "-c", releaseScript, "omarchy-sleepwalker-inhibit", "--release-if-disabled"])
  }

  Component.onCompleted: {
    releaseScript = releaseFile.text()
    refresh()
    // Fail-closed startup: the toggle persists across reboots and reloads but
    // the inhibitor does not. If the files ask for Working, ensure the block
    // at once instead of waiting for the first probe round-trip. The ensure
    // script rechecks files and logind, so a fresh install launches nothing.
    ensureInhibit()
    // Reboot restores omarchy-sleep-lock.service (enabled) even on explicit
    // OFF. Re-apply the flag once at load through the writer queue, so a
    // toggle racing startup lands after this one-shot instead of before it.
    runWrite("if [[ -f " + root.shQuote(root.lockOffToggle) + " && ! -f " + root.shQuote(root.lockToggle) + " ]]; then systemctl --user stop omarchy-sleep-lock.service >/dev/null 2>&1 || true; "
      + "else systemctl --user start omarchy-sleep-lock.service >/dev/null 2>&1 || true; fi")
  }

  Process {
    id: probe
    command: ["bash", "-c",
      "if [[ -f " + root.shQuote(root.lidToggle) + " || -f " + root.shQuote(root.lidToggleLegacy) + " ]]; then echo lid=on; else echo lid=off; fi; "
      + "if [[ -f " + root.shQuote(root.lockOffToggle) + " && ! -f " + root.shQuote(root.lockToggle) + " ]]; then echo lock=off; else echo lock=on; fi; "
      + "if systemd-inhibit --list 2>/dev/null | grep -qF 'Omarchy Sleepwalker'; then echo inhibit=on; else echo inhibit=off; fi"]
    stdout: SplitParser {
      onRead: function(line) {
        var text = String(line).trim()
        // Symmetric guard: a stale probe must not resurrect either toggle
        // while its write is still in flight (fail-quiet, refresh corrects).
        if (text === "lid=on") { if (!root.writerBusy) root.lidOn = true }
        else if (text === "lid=off") { if (!root.writerBusy) root.lidOn = false }
        else if (text === "lock=on") { if (!root.writerBusy) root.lockOnLid = true }
        else if (text === "lock=off") { if (!root.writerBusy) root.lockOnLid = false }
        else if (text === "inhibit=on") root.inhibitActive = true
        else if (text === "inhibit=off") root.inhibitActive = false
      }
    }
    onExited: function() {
      root.stateLoaded = true
      // Self-heal without a shell restart: toggle on but logind shows no
      // block (reload gap, crash, manual kill) → relaunch detached.
      // Toggle off but stray block remains → reap by verified token.
      if (!root.writerBusy) {
        if (root.lidOn === true && root.inhibitActive !== true) root.ensureInhibit()
        else if (root.lidOn !== true && root.inhibitActive === true && reapProc.running !== true) reapProc.running = true
      }
      if (root.pendingRefresh) {
        root.pendingRefresh = false
        root.refresh()
      }
    }
  }

  Process {
    id: writer
    onExited: function() {
      root.writerBusy = false
      if (root.pendingWrites.length > 0) {
        var next = root.pendingWrites.shift()
        root.runWrite(next)
      } else {
        root.refresh()
      }
    }
  }

  // The inhibitor is detached. These one-shots launch and reap it; the
  // Service never owns it as a child, so a reload or restart cannot drop the
  // block on a lid-closed laptop. Disable and removal release it explicitly.
  Process {
    id: ensureProc
    command: ["bash", "-c",
      "if [[ -f " + root.shQuote(root.lidToggle) + " || -f " + root.shQuote(root.lidToggleLegacy) + " ]]; then "
      + "if ! systemd-inhibit --list 2>/dev/null | grep -qF 'Omarchy Sleepwalker'; then "
      + root.shQuote(root.inhibitor) + " " + root.inhibitorToken + " >/dev/null 2>&1 || true; fi; fi"]
  }

  Process {
    id: reapProc
    command: [root.inhibitor, "--reap"]
  }

  FileView {
    id: togglesWatcher
    path: root.togglesDir
    watchChanges: true
    printErrors: false
    onFileChanged: root.refresh()
  }

  IpcHandler {
    target: "sleepwalker"

    function status(): string { return root.statusJson() }
    function indicatorStatus(): string {
      return JSON.stringify({ nightlight: root.nightlightOn, dnd: root.dndOn, stayAwake: root.stayAwake })
    }
    function toggleIndicator(target: string): void { root.toggleIndicator(target) }
    function toggle(): string { root.toggleLid(); return root.statusJson() }
    function lid(desired: string): string {
      if (desired === "on") root.setLid(true)
      else if (desired === "off") root.setLid(false)
      else if (desired === undefined || desired === null || desired === "") root.toggleLid()
      else return JSON.stringify({ error: "lid: expected on|off, got '" + desired + "'" })
      return root.statusJson()
    }
  }
}
