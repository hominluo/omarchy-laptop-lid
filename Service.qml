import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import Quickshell.Services.UPower
import "Policy.js" as Policy

// The one object in the shell that owns the lid policy.
//
// The bar builds one copy of every widget per monitor, so the widget cannot
// own anything: two screens used to mean two modes, two inhibitors and two
// lid watchers, and a mode picked on one screen left the other copy holding
// the lid open. Everything with state or a process lives here, once; each
// Panel.qml is only a view that finds this service through
// bar.shell.serviceFor() and calls its set...() functions.
//
// Why an inhibitor and not the logind config: /etc/systemd/logind.conf.d is
// root-owned, so a bar switch would need an authentication prompt for every
// change and a reload of logind. logind consults handle-lid-switch inhibitors
// before it acts, so holding one keeps the machine awake with no privileges,
// applies instantly, and goes away with the session. bin/lid-inhibit holds
// it; see that file for how a shell restart hands the lock over instead of
// dropping it with the lid shut.
//
// An inhibitor can only stop logind. Where sleep was chosen and logind would
// leave the machine up - Omarchy has it ignore the lid on external power -
// the service asks for the sleep itself (bin/lid-sleep, see "sleeping").
//
// The flip side is that an inhibitor blocks logind's whole lid action,
// including Omarchy's lock-before-suspend. Omarchy 4.5 locks on lid close
// itself (a switch:on binding running omarchy-system-lid-close); where that
// binding is missing the service watches the lid and locks, except while an
// external display is attached (closing the lid is docking then, not walking
// away).
//
// NAMING: no property here may start with "on" followed by a capital letter.
// QML reads `onBattery: ...` as a signal handler for a property called
// `battery` when one exists - which is exactly how 1.0.0-1.1.2 shipped an
// "AC only" mode that never let go on battery.
Item {
  id: root

  // Injected by the shell.
  property string omarchyPath: ""
  property var shell: null
  property var manifest: null
  property var barWidgetRegistry: null
  property var pluginRegistry: null

  readonly property string pluginVersion: manifest && manifest.version ? String(manifest.version) : ""
  readonly property string stateDir: Quickshell.env("HOME") + "/.local/state/omarchy/lid-policy"
  readonly property string statePath: stateDir + "/state.json"
  // Next to this file wherever the plugin is installed, not a fixed path.
  readonly property string inhibitScript: root.localPath("bin/lid-inhibit")
  readonly property string nativeLockScript: root.localPath("bin/native-lid-lock")
  readonly property string sleepScript: root.localPath("bin/lid-sleep")

  function localPath(relative) {
    return decodeURIComponent(String(Qt.resolvedUrl(relative)).replace(/^file:\/\//, ""))
  }

  // ---------- chosen policy (state.json) ----------

  // What closing the lid does on each power source (Policy.CHOICES). The
  // default is to leave both to the system: installing the plugin does not
  // change what the lid does until something is picked.
  property string acChoice: "system"
  property string batteryChoice: "system"
  // Battery level at which staying awake on battery ends. 0 is never.
  property int batteryFloor: 10
  // Stay awake for one close, whatever the choices say.
  property bool next: false
  property bool nextClosed: false
  property bool lockOnLid: true
  property bool stateReady: false
  // stateReady was forced by the safety timeout, not by a load, a first run
  // or a user choice: the policy in force is a default nobody chose.
  property bool stateFromFallback: false
  // Set as soon as the user picks anything, so a slow state load cannot
  // overwrite a fresh choice.
  property bool stateTouched: false
  property bool savePending: false

  // ---------- power ----------

  readonly property var battery: UPower.displayDevice
  readonly property bool batteryPresent: !!battery && battery.isPresent
  readonly property bool batteryDischarging:
    root.batteryPresent && root.battery.state === UPowerDeviceState.Discharging
  readonly property int batteryPercent: {
    var device = root.battery
    if (!device || !device.isPresent) return -1
    var fraction = Number(device.percentage)
    if (!isFinite(fraction)) return -1
    return Math.round(Math.max(0, Math.min(1, fraction)) * 100)
  }

  // ---------- logind (live, over D-Bus) ----------

  // Asked in one busctl call, in this order (Policy.parseLogindProbe relies on
  // it). HandleLidSwitch* only move when logind reloads; Docked and
  // OnExternalPower have no change signal, so they are polled.
  readonly property var logindPropertyNames: [
    "HandleLidSwitch", "HandleLidSwitchExternalPower", "HandleLidSwitchDocked",
    "Docked", "OnExternalPower", "LidClosed"
  ]
  property var logind: ({})
  property bool logindReady: false
  property bool logindExternalPower: true
  // The first probe has answered (or failed); the inhibitor is not armed
  // before that, so an AC-only policy does not start, stop and start again.
  property bool powerKnown: false
  // logind's raw inhibitor list from the last probe, and this user's uid.
  property var inhibitorList: []
  property int ownUid: -1

  readonly property bool externalPower: root.logindReady ? root.logindExternalPower : !UPower.onBattery
  readonly property bool runningOnBattery: Policy.runningOnBattery(
    root.logindReady, root.logindExternalPower, UPower.onBattery, root.batteryDischarging)

  // ---------- decisions ----------

  readonly property string choice: Policy.currentChoice(
    root.acChoice, root.batteryChoice, root.next, root.runningOnBattery)
  // Changes with every pick, and never with the power source.
  readonly property string policyKey: [root.acChoice, root.batteryChoice, root.next].join("/")
  // Too little battery left to stay awake. Latched, so see updateFloor().
  property bool lowBattery: false

  function updateFloor() {
    root.lowBattery = Policy.floorHit(root.lowBattery, root.batteryFloor, root.runningOnBattery, root.batteryPercent)
  }
  onBatteryPercentChanged: root.updateFloor()
  onBatteryFloorChanged: root.updateFloor()
  onRunningOnBatteryChanged: root.updateFloor()

  readonly property bool shouldInhibit: Policy.shouldInhibit(root.choice, root.lowBattery)

  readonly property var lidResolution: Policy.lidAction(root.logind, root.externalPower)
  // What logind would do with a close if nobody inhibited it.
  readonly property string lidAction: root.lidResolution.action
  readonly property string lidActionSource: root.lidResolution.source
  // A display somebody sits at. logind misses some (USB-C on some machines),
  // so Hyprland's list counts too.
  readonly property bool displayAttached: {
    var list = Hyprland.monitors ? Hyprland.monitors.values : []
    for (var i = 0; i < list.length; i++)
      if (list[i] && Policy.isExternalOutput(list[i].name)) return true
    return false
  }
  readonly property bool docked: root.displayAttached || (root.logindReady && root.logind.Docked === true)

  // Sleep was chosen, but logind is set to shut down or restart instead: the
  // one thing the plugin does not step in front of. null when nothing is.
  readonly property var policyConflict: root.logindReady
    ? Policy.policyConflict(root.acChoice, root.batteryChoice, root.logind) : null

  // What a close comes to on each power source, for the panel.
  readonly property string acOutcome: root.outcomeFor(root.acChoice, true)
  readonly property string batteryOutcome: root.outcomeFor(root.batteryChoice, false)

  function outcomeFor(choice, external) {
    return Policy.outcome(choice, !external && root.lowBattery, external, root.logind, root.docked)
  }

  // ---------- the inhibitor ----------

  property bool started: false
  // True only after bin/lid-inhibit reports that logind granted the lock.
  property bool inhibitHeld: false
  // The systemd-inhibit holding our lock (from the helper's "held <pid>"),
  // so logind's list can tell our entry from one an earlier shell left.
  property int ownInhibitorPid: 0
  // The choices the current inhibitor was started for: when the policy turns
  // against holding while they are unchanged, the power source moved or the
  // battery ran low.
  property string heldForPolicy: ""
  property bool releasing: false
  property string lastError: ""
  property int failures: 0

  readonly property bool inhibitPending: root.started && root.shouldInhibit && !root.inhibitHeld

  // Lid locks held by anything but our current inhibitor: other programs,
  // and our own holder from an earlier shell (stray) during its grace period.
  // While one exists a lid close does nothing.
  readonly property var otherHolders: Policy.otherLidHolders(root.inhibitorList, root.ownInhibitorPid, root.ownUid)
  readonly property int strayHolders: Policy.strayHolderCount(root.otherHolders)

  // What a lid close does right now: "keep" or one of logind's actions.
  readonly property string effectiveAction:
    Policy.effectiveAction(root.inhibitHeld, root.otherHolders.length, root.choice, root.lowBattery,
      root.externalPower, root.logind, root.docked)

  // ---------- lid switch ----------

  property string lidPath: ""
  property bool lidClosed: false
  // The first sample is a baseline, not a close: a shell restart with the lid
  // already shut must not lock the screen.
  property bool lidSeen: false
  property bool lidProbeDone: false
  // The close-time lock was skipped because a display was attached. If that
  // display goes away with the lid still shut, the lock is due after all.
  property bool lockSkippedDocked: false
  property bool undockCheckPending: false
  // A display went away since the lid was last seen open: a close noticed
  // after that may have been decided (by Omarchy, at the switch event) while
  // the display was still attached.
  property bool monitorRemovedSinceOpen: false

  // Does Omarchy itself lock on a lid close? Its switch binding runs
  // independently of any inhibitor, so when it is present the plugin must
  // not add a second lock and the panel's toggle has nothing to switch off.
  property bool nativeLidLock: false

  readonly property bool pluginMayLock: root.lockOnLid && !root.nativeLidLock
  // Somebody locks on lid close (the plugin or Omarchy), so the service must
  // see a close promptly: it decides docked/undocked, and Omarchy's close-time
  // decision has to be matched against the displays of that moment.
  readonly property bool lidWatchFast: root.lockOnLid || root.nativeLidLock

  // ---------- persistence ----------

  function loadState(text) {
    if (!root.stateTouched) {
      var parsed = Policy.parseState(text)
      if (parsed.ac !== undefined) root.acChoice = parsed.ac
      if (parsed.battery !== undefined) root.batteryChoice = parsed.battery
      if (parsed.batteryFloor !== undefined) root.batteryFloor = parsed.batteryFloor
      if (parsed.next !== undefined) root.next = parsed.next
      if (parsed.nextClosed !== undefined) root.nextClosed = parsed.nextClosed
      if (parsed.lockOnLid !== undefined) root.lockOnLid = parsed.lockOnLid
    }
    root.updateFloor()
    root.stateReady = true
    root.trackNext()
  }

  function saveState() {
    // A private temp file renamed into place: a crash or a second rapid click
    // cannot leave a truncated state.json. A click while a write is in flight
    // queues one more write instead of losing the last choice.
    if (saveProc.running) {
      root.savePending = true
      return
    }
    saveProc.command = [
      "bash", "-c",
      'dir="$0"; '
        + 'mkdir -p "$dir" || exit 1; '
        + 'tmp="$dir/.state.$$.tmp"; '
        + 'printf \'%s\\n\' "$1" > "$tmp" || exit 1; '
        + 'mv -f "$tmp" "$dir/state.json"',
      root.stateDir,
      Policy.formatState({
        ac: root.acChoice, battery: root.batteryChoice, batteryFloor: root.batteryFloor,
        next: root.next, nextClosed: root.nextClosed, lockOnLid: root.lockOnLid
      })
    ]
    saveProc.running = true
  }

  // Somebody picked something: from here on the state is a choice, whatever
  // the file turns out to hold.
  function picked() {
    root.stateTouched = true
    root.stateReady = true
    root.stateFromFallback = false
    root.sleepError = ""
    root.saveState()
  }

  // Both at once, so a change of both is one change to the inhibitor.
  function setChoices(ac, battery) {
    if (!Policy.isChoice(ac) || !Policy.isChoice(battery)) return
    if (root.acChoice === ac && root.batteryChoice === battery) return
    root.holdSync = true
    root.acChoice = ac
    root.batteryChoice = battery
    root.holdSync = false
    root.picked()
    root.policyChanged()
  }

  function setAcChoice(c) { root.setChoices(c, root.batteryChoice) }
  function setBatteryChoice(c) { root.setChoices(root.acChoice, c) }

  function setBatteryFloor(n) {
    if (!Policy.isFloor(n) || root.batteryFloor === n) return
    root.batteryFloor = n
    root.picked()
  }

  function setNext(v) {
    v = v === true
    if (root.next === v) return
    root.nextClosed = v && root.lidClosed
    root.next = v
    root.picked()
    root.policyChanged()
  }

  function setLockOnLid(v) {
    v = v === true
    if (root.lockOnLid === v) return
    root.lockOnLid = v
    root.picked()
  }

  // Move "stay awake next time" along with the lid, once both are known.
  function trackNext() {
    if (!root.stateReady || !root.lidSeen) return
    var n = Policy.advanceNext(root.next, root.nextClosed, root.lidClosed)
    if (n.next === root.next && n.nextClosed === root.nextClosed) return
    root.nextClosed = n.nextClosed
    root.next = n.next
    root.saveState()
  }

  FileView {
    id: stateFile
    path: root.statePath
    watchChanges: false
    printErrors: false
    onLoaded: root.loadState(text())
    // No state.json yet (first run) is not an error: keep the defaults.
    onLoadFailed: root.loadState("")
  }

  Process {
    id: saveProc
    onExited: {
      if (!root.savePending) return
      root.savePending = false
      root.saveState()
    }
  }

  // ---------- inhibitor lifecycle ----------

  // Armed only once the saved choices and the power source are known. Then
  // either take the lock (the helper retires an earlier shell's holder after
  // its own lock is granted, so a closed lid is never left uninhibited in
  // between), or, when nothing should be held, retire such holders now.
  readonly property bool readyToStart: root.stateReady && root.powerKnown

  function start() {
    if (root.started) return
    root.started = true
    // Never retire an earlier shell's holder on a policy nobody chose.
    if (!root.shouldInhibit && !root.stateFromFallback) root.sweep()
    root.syncInhibitor()
  }

  function sweep() {
    if (!sweepProc.running) sweepProc.running = true
  }

  onReadyToStartChanged: if (root.readyToStart) root.start()

  // A logind that never answers must not leave the policy unapplied: the
  // power source then falls back to UPower.
  Timer {
    interval: 4000
    running: !root.powerKnown
    onTriggered: root.powerKnown = true
  }

  // The state file always answers (loaded, or failed for a first run); this
  // is only the backstop for one that never does, long enough for an earlier
  // shell's holder to have run out its grace period.
  Timer {
    interval: 30000
    running: !root.stateReady
    onTriggered: {
      root.stateFromFallback = true
      root.stateReady = true
    }
  }

  Process {
    id: sweepProc
    command: ["bash", root.inhibitScript, "--sweep"]
    // Show the result now rather than at the next poll.
    onExited: refreshAfterSweep.restart()
  }

  // logind drops a lock when its holder's pipe closes, a moment after the
  // holder exits.
  Timer {
    id: refreshAfterSweep
    interval: 700
    onTriggered: root.refresh()
  }

  Process {
    id: inhibitor
    command: ["bash", root.inhibitScript]
    stdinEnabled: true
    stdout: SplitParser {
      onRead: data => {
        var m = /^held(?:\s+(\d+))?$/.exec(String(data).trim())
        if (!m) return
        root.ownInhibitorPid = m[1] ? Number(m[1]) : 0
        root.inhibitHeld = !root.releasing
        root.lastError = ""
        root.failures = 0
      }
    }
    stderr: SplitParser {
      onRead: data => {
        var line = String(data).trim()
        if (line !== "") root.lastError = line
      }
    }
    onExited: {
      root.inhibitHeld = false
      root.ownInhibitorPid = 0
      var wasReleasing = root.releasing
      root.releasing = false
      releaseFallback.stop()
      powerConfirm.stop()
      // logind's list still holds the entry until the next probe, and with
      // ownInhibitorPid cleared it would read as a stray: look again now.
      refreshAfterSweep.restart()
      if (!root.started || !root.shouldInhibit) return
      if (wasReleasing) {
        // The policy flipped back while a release was in flight.
        Qt.callLater(root.syncInhibitor)
      } else {
        // logind restarted, an OOM kill, an access denial: try again rather
        // than stay silently released.
        root.failures++
        rearmTimer.restart()
      }
    }
  }

  Timer {
    id: rearmTimer
    interval: 3000
    onTriggered: root.syncInhibitor()
  }

  // The helper exits within a second of "release"; if it somehow does not,
  // stop it - and since a signal is not a release (its holder would keep a
  // shut lid for the grace period), retire the lock directly as well.
  Timer {
    id: releaseFallback
    interval: 3000
    onTriggered: {
      if (inhibitor.running) inhibitor.running = false
      if (!root.shouldInhibit) root.sweep()
    }
  }

  // Tells the helper the shell is still responsive. A hung event loop cannot
  // react to a pulled charger, so the helper treats silence as a dead shell.
  Timer {
    interval: 5000
    repeat: true
    running: inhibitor.running && !root.releasing
    onTriggered: inhibitor.write("ping\n")
  }

  // With the lid shut a release suspends the machine at once, and cannot be
  // taken back. When nobody picked anything (the power source moved, or the
  // battery ran low), confirm it with a fresh reading first.
  Timer {
    id: powerConfirm
    interval: 6000
    onTriggered: if (!root.shouldInhibit) root.releaseNow()
  }

  function releaseNow() {
    powerConfirm.stop()
    if (!inhibitor.running || root.releasing) return
    // Release is a command, not a signal: a signal means the shell is going
    // away, and the helper then keeps a shut lid inhibited until the next
    // shell takes over.
    root.releasing = true
    root.inhibitHeld = false
    inhibitor.write("release\n")
    releaseFallback.restart()
  }

  // Set while setChoices() is between its two assignments.
  property bool holdSync: false

  function syncInhibitor() {
    if (!root.started || root.holdSync) return
    if (root.shouldInhibit) {
      powerConfirm.stop()
      // Follows picks made while holding, so a later power-only change is
      // still recognised as one.
      root.heldForPolicy = root.policyKey
      if (!inhibitor.running) {
        rearmTimer.stop()
        inhibitor.running = true
      }
      return
    }
    rearmTimer.stop()
    if (!inhibitor.running || root.releasing) return
    if (root.lidClosed && root.policyKey === root.heldForPolicy) {
      if (!powerConfirm.running) {
        powerConfirm.restart()
        root.refresh()
      }
      return
    }
    root.releaseNow()
  }

  onShouldInhibitChanged: root.syncInhibitor()

  // ---------- sleeping ----------

  // The lid is shut, sleep was chosen, and nothing but this service is going
  // to do it. Somebody else's lid inhibitor means they want it awake.
  readonly property bool sleepDue: root.started && root.logindReady && root.lidSeen && root.lidClosed
    && !root.inhibitHeld && root.otherHolders.length === 0
    && Policy.needsOwnSleep(root.choice, root.lowBattery, root.externalPower, root.logind, root.docked)
  // This is the close itself: sleep right away. In every other case - a
  // display unplugged or a charger plugged in with the lid already shut, a
  // wake-up nobody opened the lid for, a shell that started with it shut, a
  // sleep that was refused - wait a minute first. Displays drop out for
  // moments, and a machine that will not stay asleep must not be hammered.
  property bool sleepAtOnce: false
  property string sleepError: ""

  onSleepDueChanged: if (!root.sleepDue) root.sleepAtOnce = false

  Timer {
    interval: root.sleepAtOnce ? 2000 : 60000
    repeat: true
    running: root.sleepDue
    onTriggered: {
      root.sleepAtOnce = false
      if (sleepProc.running) return
      sleepProc.reason = ""
      sleepProc.command = ["bash", root.sleepScript, Policy.sleepAction(root.logind)]
      sleepProc.running = true
    }
  }

  // Checks the lid and the displays once more itself before it asks.
  Process {
    id: sleepProc
    property string reason: ""
    stderr: SplitParser {
      onRead: data => {
        if (sleepProc.reason === "") sleepProc.reason = String(data).trim().substring(0, 200)
      }
    }
    onExited: exitCode => {
      root.sleepError = exitCode === 1 ? (sleepProc.reason || "unknown error") : ""
      if (exitCode === 1) console.warn("Laptop Lid: sleep was refused: " + root.sleepError)
    }
  }

  // ---------- lid switch ----------

  Process {
    id: lidProbe
    command: [
      "bash", "-c",
      'for f in /proc/acpi/button/lid/*/state; do [ -r "$f" ] && { printf "%s\\n" "$f"; break; }; done; true'
    ]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.lidPath = text.trim()
        root.lidProbeDone = true
      }
    }
  }

  // procfs never raises inotify events, so the file is polled: every second
  // while the service may have to lock, otherwise every three (that only
  // keeps the panel's "lid open/shut" honest). Without an ACPI lid, logind's
  // LidClosed from the regular probe stands in.
  FileView {
    id: lidFile
    path: root.lidPath
    watchChanges: false
    printErrors: false
    onLoaded: root.applyLidState(/closed/i.test(String(text())))
  }

  Timer {
    interval: root.lidWatchFast ? 1000 : 3000
    repeat: true
    running: root.lidPath !== ""
    onTriggered: lidFile.reload()
  }

  // No ACPI lid: logind's LidClosed, every second while the service may have
  // to lock (the regular probe is far too slow to lock on).
  Process {
    id: lidClosedProbe
    command: [
      "busctl", "--json=short", "get-property", "org.freedesktop.login1", "/org/freedesktop/login1",
      "org.freedesktop.login1.Manager", "LidClosed"
    ]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        try {
          var v = JSON.parse(text)
          if (v && v.type === "b") root.applyLidState(v.data === true)
        } catch (e) {}
      }
    }
  }

  Timer {
    interval: 1000
    repeat: true
    running: root.lidProbeDone && root.lidPath === "" && root.lidWatchFast
    onTriggered: if (!lidClosedProbe.running) lidClosedProbe.running = true
  }

  function applyLidState(closed) {
    var firstSample = !root.lidSeen
    root.lidSeen = true
    var wasOpen = !root.lidClosed
    root.lidClosed = closed
    if (!closed) {
      root.lockSkippedDocked = false
      root.undockCheckPending = false
      root.monitorRemovedSinceOpen = false
    }
    // Starting with the lid already shut is not a close and never locks, but
    // if it is docked an unplug later still has to lock.
    if (firstSample && closed && !baselineProbe.running) baselineProbe.running = true
    root.trackNext()
    if (!firstSample && closed && wasOpen) root.lidClosedNow()
    // A release held back for the closed lid may go ahead now it is open.
    if (!closed && powerConfirm.running) root.syncInhibitor()
  }

  function lidClosedNow() {
    root.sleepError = ""
    root.sleepAtOnce = root.sleepDue
    root.refresh()
    // Always look: even when Omarchy does the locking, the service has to
    // know whether the close was docked, for the undock check below.
    if (!monitorProbe.running) monitorProbe.running = true
  }

  // Docked is not walking away: with an external display attached the
  // machine is at a desk, and locking on every lid close would be hostile.
  Process {
    id: monitorProbe
    command: ["hyprctl", "monitors", "-j"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        // A failed probe must not cost the lock: only a confirmed external
        // display skips it.
        if (Policy.hasExternalOutput(text) === true) {
          root.lockSkippedDocked = true
          return
        }
        if (Policy.pluginShouldLock(root.lockOnLid, root.nativeLidLock)) {
          root.lock()
        } else if (Policy.confirmLockDue(root.lockOnLid, root.nativeLidLock)) {
          // Omarchy's binding should be locking right now; check that it did.
          nativeLockCheck.restart()
        } else if (root.monitorRemovedSinceOpen
                   && Policy.shouldLockAfterUndock(root.lockOnLid, root.nativeLidLock, root.effectiveAction, root.sleepDue)) {
          // Omarchy decided at the close itself, possibly while the display
          // that is gone now was still attached, and skipped its lock.
          root.lock()
        }
      }
    }
  }

  Process {
    id: baselineProbe
    command: ["hyprctl", "monitors", "-j"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: if (root.lidClosed && Policy.hasExternalOutput(text) === true) root.lockSkippedDocked = true
    }
  }

  // The display a docked close was skipped for has gone, the lid is still
  // shut and the session stays up: lock now, unless another display is still
  // attached.
  Process {
    id: undockProbe
    command: ["hyprctl", "monitors", "-j"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (!root.lidClosed || !root.lockSkippedDocked) return
        if (Policy.hasExternalOutput(text) === true) return
        if (!Policy.shouldLockAfterUndock(root.lockOnLid, root.nativeLidLock, root.effectiveAction, root.sleepDue)) return
        root.lockSkippedDocked = false
        root.lock()
      }
    }
  }

  // Long enough for Omarchy's lid-close script to have asked for the lock,
  // short enough that an unlocked session is not left open for long.
  Timer {
    id: nativeLockCheck
    interval: 3000
    onTriggered: {
      if (!root.lidClosed || root.lockSkippedDocked) return
      if (!Policy.confirmLockDue(root.lockOnLid, root.nativeLidLock)) return
      if (!lockStateProbe.running) lockStateProbe.running = true
    }
  }

  Process {
    id: lockStateProbe
    command: ["omarchy-shell", "lock", "isLocked"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (Policy.sessionConfirmedLocked(text)) return
        if (!root.lidClosed || root.lockSkippedDocked) return
        console.warn("Laptop Lid: Omarchy's lid binding did not lock the session; locking it")
        root.lock()
      }
    }
  }

  function lock() {
    if (!lockProc.running) lockProc.running = true
  }

  Process {
    id: lockProc
    command: ["omarchy", "system", "lock"]
  }

  // A switch:on binding for this machine's own lid switch, backed by
  // Omarchy's lid-close script (see bin/native-lid-lock).
  Process {
    id: nativeLidProbe
    command: ["bash", root.nativeLockScript]
    onExited: exitCode => {
      root.nativeLidLock = exitCode === 0
      if (root.nativeProbeQueued) {
        root.nativeProbeQueued = false
        Qt.callLater(root.probeNativeLock)
      }
    }
  }

  property bool nativeProbeQueued: false

  function probeNativeLock() {
    if (nativeLidProbe.running) root.nativeProbeQueued = true
    else nativeLidProbe.running = true
  }

  // ---------- logind probe ----------

  Process {
    id: logindProbe
    command: [
      "bash", "-c",
      's=org.freedesktop.login1; o=/org/freedesktop/login1; m=org.freedesktop.login1.Manager; '
        + 'busctl --json=short get-property "$s" "$o" "$m" "$@" 2>/dev/null '
        + '| while IFS= read -r line; do printf "P %s\\n" "$line"; done; '
        + 'printf "I %s\\n" "$(busctl --json=short call "$s" "$o" "$m" ListInhibitors 2>/dev/null)"; '
        + 'printf "U %s\\n" "$(id -u)"',
      "lid-probe"
    ].concat(root.logindPropertyNames)
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyLogind(text)
    }
    // A refresh asked for while a probe was already out runs right after it,
    // so a decision waiting on fresh data never gets the older answer.
    onExited: {
      if (!root.refreshQueued) return
      root.refreshQueued = false
      Qt.callLater(root.refresh)
    }
  }

  property bool refreshQueued: false
  property string lastSweepKey: ""
  property real lastSweepAt: 0

  function applyLogind(text) {
    var r = Policy.parseLogindProbe(text, root.logindPropertyNames)
    var list = r.inhibitors || []
    if (r.uid >= 0) root.ownUid = r.uid
    if (JSON.stringify(list) !== JSON.stringify(root.inhibitorList)) root.inhibitorList = list

    // Our own holder left behind (a release that ended in a signal, an
    // earlier shell's grace holder) while nothing should be held: retire it
    // rather than let it keep the lid for the rest of its grace period. Not
    // on a policy nobody chose, and not over and over for the same holders.
    if (root.started && !root.shouldInhibit && !inhibitor.running && !root.stateFromFallback
        && root.strayHolders > 0) {
      var key = root.otherHolders.filter(function(h) { return h.stray }).map(function(h) { return h.pid }).join(",")
      var now = Date.now()
      if (key !== root.lastSweepKey || now - root.lastSweepAt > 15000) {
        root.lastSweepKey = key
        root.lastSweepAt = now
        root.sweep()
      }
    }

    if (root.undockCheckPending && !root.refreshQueued) {
      root.undockCheckPending = false
      if (root.lidClosed && root.lockSkippedDocked && !undockProbe.running) undockProbe.running = true
    }

    if (!r.parsedAny) {
      // logind gone or busctl missing: fall back to UPower rather than keep a
      // stale policy around that would make every label a guess.
      root.logindReady = false
      root.powerKnown = true
      return
    }
    if (JSON.stringify(r.properties) !== JSON.stringify(root.logind)) root.logind = r.properties
    if (typeof r.properties.OnExternalPower === "boolean")
      root.logindExternalPower = r.properties.OnExternalPower
    if (root.lidPath === "" && typeof r.properties.LidClosed === "boolean")
      root.applyLidState(r.properties.LidClosed)
    root.logindReady = true
    root.powerKnown = true
  }

  function refresh() {
    if (logindProbe.running) root.refreshQueued = true
    else logindProbe.running = true
  }

  // Power source and docked state have no change signal: poll, faster while
  // the policy depends on the power source. Each tick also re-checks the
  // inhibitor, which covers a helper that failed to start at all.
  Timer {
    interval: root.acChoice !== root.batteryChoice ? 5000 : 15000
    repeat: true
    running: true
    onTriggered: {
      root.refresh()
      root.syncInhibitor()
    }
  }

  // A display coming or going changes logind's docked answer a moment later.
  // A display going away with the lid shut may also make a lock due.
  Timer {
    id: refreshSoon
    interval: 1500
    onTriggered: {
      if (root.lidClosed && root.lockSkippedDocked) root.undockCheckPending = true
      root.refresh()
    }
  }

  // UPower notices a cable before anything else does; ask logind right then.
  Connections {
    target: root.battery
    function onStateChanged() { root.refresh() }
  }

  Connections {
    target: UPower
    function onOnBatteryChanged() { root.refresh() }
  }

  Connections {
    target: Hyprland
    function onRawEvent(event) {
      var name = event ? String(event.name) : ""
      if (name === "configreloaded") root.probeNativeLock()
      else if (name.indexOf("monitoradded") === 0 || name.indexOf("monitorremoved") === 0) {
        if (name.indexOf("monitorremoved") === 0) root.monitorRemovedSinceOpen = true
        refreshSoon.restart()
      }
    }
  }

  function policyChanged() {
    root.refresh()
    // Keeps heldForPolicy current when the new choices hold too (awake on AC
    // stays, battery changes), so a later power-only change is recognised.
    root.syncInhibitor()
  }

  Component.onCompleted: {
    lidProbe.running = true
    root.probeNativeLock()
    root.refresh()
  }

  // ---------- scripting ----------
  //
  //   omarchy-shell io.github.hominluo.lid.ctl ac sleep
  //   omarchy-shell io.github.hominluo.lid.ctl battery awake
  //   omarchy-shell io.github.hominluo.lid.ctl next on
  //   omarchy-shell io.github.hominluo.lid.ctl floor 20
  //   omarchy-shell io.github.hominluo.lid.ctl lock off
  //   omarchy-shell io.github.hominluo.lid.ctl status
  IpcHandler {
    target: "io.github.hominluo.lid.ctl"

    function ac(choice: string): string {
      var c = String(choice).trim().toLowerCase()
      if (!Policy.isChoice(c)) return "invalid choice: " + c + " (expected " + Policy.CHOICES.join(", ") + ")"
      root.setAcChoice(c)
      return root.acChoice
    }

    function battery(choice: string): string {
      var c = String(choice).trim().toLowerCase()
      if (!Policy.isChoice(c)) return "invalid choice: " + c + " (expected " + Policy.CHOICES.join(", ") + ")"
      root.setBatteryChoice(c)
      return root.batteryChoice
    }

    // Both at once, by the names 1.x used.
    function mode(m: string): string {
      var v = String(m).trim().toLowerCase()
      var c = Policy.modeChoices(v)
      if (!c) return "invalid mode: " + v + " (expected " + Object.keys(Policy.MODES).join(", ") + ")"
      root.setChoices(c.ac, c.battery)
      return Policy.modeName(root.acChoice, root.batteryChoice)
    }

    function floor(percent: string): string {
      var s = String(percent).trim().toLowerCase()
      var n = s === "off" ? 0 : Number(s)
      if (s === "" || !Policy.isFloor(n)) return "invalid level: " + s + " (expected off, 10, 20 or 30)"
      root.setBatteryFloor(n)
      return root.batteryFloor > 0 ? String(root.batteryFloor) : "off"
    }

    function next(v: string): string {
      var s = String(v).trim().toLowerCase()
      if (s === "on" || s === "true" || s === "1") root.setNext(true)
      else if (s === "off" || s === "false" || s === "0") root.setNext(false)
      else return "invalid value: " + s + " (expected on or off)"
      return root.next ? "on" : "off"
    }

    function lock(v: string): string {
      var s = String(v).trim().toLowerCase()
      if (s === "on" || s === "true" || s === "1") root.setLockOnLid(true)
      else if (s === "off" || s === "false" || s === "0") root.setLockOnLid(false)
      else return "invalid value: " + s + " (expected on or off)"
      return root.lockOnLid ? "on" : "off"
    }

    function status(): string {
      return JSON.stringify({
        version: root.pluginVersion,
        mode: Policy.modeName(root.acChoice, root.batteryChoice),
        ac: root.acChoice,
        battery: root.batteryChoice,
        batteryFloor: root.batteryFloor,
        batteryPercent: root.batteryPercent,
        lowBattery: root.lowBattery,
        next: root.next,
        lockOnLid: root.lockOnLid,
        requested: root.shouldInhibit,
        inhibiting: root.inhibitHeld,
        inhibitorProcess: inhibitor.running,
        lastError: root.lastError,
        effective: root.effectiveAction,
        sleepDue: root.sleepDue,
        sleepError: root.sleepError,
        conflict: root.policyConflict !== null,
        conflictDetail: root.policyConflict,
        onBattery: root.runningOnBattery,
        onExternalPower: root.externalPower,
        batteryDischarging: root.batteryDischarging,
        lidClosed: root.lidClosed,
        lidAction: root.lidAction,
        lidActionSource: root.lidActionSource,
        docked: root.docked,
        otherLidInhibitors: root.otherHolders,
        nativeLidLock: root.nativeLidLock,
        logind: root.logindReady,
        policy: root.logind
      })
    }
  }
}
