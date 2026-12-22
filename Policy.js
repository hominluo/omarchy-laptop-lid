.pragma library

// The plugin's decisions, as plain functions of their inputs. Service.qml
// feeds them live values and the panel reads the results; nothing here
// touches QML, so the rules can be checked with node (see tests/policy.test.js).

var MODES = ["awake", "ac", "battery", "suspend"]
var OWN_WHO = "Omarchy lid policy"

// Lid actions that put the machine to sleep. "ignore" leaves it awake, "lock"
// only locks the screen, and poweroff/reboot/halt/kexec take it down.
var SLEEP_ACTIONS = ["suspend", "hibernate", "hybrid-sleep", "suspend-then-hibernate", "sleep"]

function isMode(m) {
  return MODES.indexOf(m) !== -1
}

function actionSleeps(action) {
  return SLEEP_ACTIONS.indexOf(action) !== -1
}

// Actions after which the machine is still running with the session open,
// which is when somebody has to lock the screen.
function actionStaysUp(action) {
  return action === "keep" || action === "ignore" || action === "lock"
}

// "Plugged in" follows logind's OnExternalPower: logind is the process that
// decides what a lid close does, and this is the flag it branches on, so the
// plugin and logind can never disagree about which half of a mode applies.
// A discharging pack is not allowed to overrule it - some firmwares report
// "discharging" on AC at a charge limit or on a weak charger, and a single such
// sample would release the lid. Only without logind do UPower's OnBattery and
// the pack's state decide.
function runningOnBattery(logindReady, logindExternalPower, upowerOnBattery, batteryDischarging) {
  if (logindReady) return logindExternalPower !== true
  return upowerOnBattery === true || batteryDischarging === true
}

// The one decision the plugin exists to make.
function shouldInhibit(mode, onBattery) {
  if (mode === "awake") return true
  if (mode === "ac") return !onBattery
  if (mode === "battery") return onBattery
  return false
}

function nonEmpty(v) {
  return typeof v === "string" && v !== ""
}

// What logind does with a lid close when nobody inhibits it, resolved the
// way logind resolves it: docked or external display first, then external
// power, then the plain lid action. Returns { action, source }.
function lidAction(cfg, externalPower) {
  cfg = cfg || {}
  if (cfg.Docked === true)
    return { action: nonEmpty(cfg.HandleLidSwitchDocked) ? cfg.HandleLidSwitchDocked : "ignore",
             source: "HandleLidSwitchDocked" }
  if (nonEmpty(cfg.HandleLidSwitchExternalPower) && externalPower === true)
    return { action: cfg.HandleLidSwitchExternalPower, source: "HandleLidSwitchExternalPower" }
  return { action: nonEmpty(cfg.HandleLidSwitch) ? cfg.HandleLidSwitch : "suspend",
           source: "HandleLidSwitch" }
}

// Parse the logind probe's output: "P <json>" lines, one per property in the
// order asked for, and one "I <json>" line holding ListInhibitors. Lines
// that do not parse are skipped, so a partial answer still yields what it can.
function parseLogindProbe(text, propertyNames) {
  var out = { properties: {}, parsedAny: false, inhibitors: null, uid: -1 }
  var lines = String(text || "").split("\n")
  var index = 0
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i]
    var tag = line.substring(0, 2)
    var body = line.substring(2)
    if (tag === "P ") {
      var name = propertyNames[index++]
      if (name === undefined) continue
      try {
        var value = JSON.parse(body)
        if (value && (value.type === "s" || value.type === "b")) {
          out.properties[name] = value.data
          out.parsedAny = true
        }
      } catch (e) {}
    } else if (tag === "U ") {
      var uid = parseInt(body, 10)
      if (isFinite(uid) && uid >= 0) out.uid = uid
    } else if (tag === "I ") {
      try {
        var reply = JSON.parse(body)
        if (reply && Array.isArray(reply.data) && Array.isArray(reply.data[0]))
          out.inhibitors = reply.data[0]
      } catch (e) {}
    }
  }
  return out
}

// handle-lid-switch locks held by anything but this plugin's current
// inhibitor: Omarchy's own clamshell inhibitor for displays logind does not
// count, a presentation tool, a manual systemd-inhibit - and this plugin's
// own holder left by an earlier shell, still in its grace period (marked
// stray). While one is held a lid close does nothing, whatever the mode says.
// "block" and "block-weak" both stop logind's lid action (logind starts it
// itself, so the weak exemption for privileged callers never applies);
// "delay" is not accepted for lid locks at all. ownPid is the systemd-inhibit
// this plugin holds now, 0 when it holds none; ownUid is this user's uid, so
// another user's Laptop Lid (which this session could not retire anyway) is
// an ordinary holder, not a stray of ours. Entries are
// [what, who, why, mode, uid, pid].
function otherLidHolders(inhibitors, ownPid, ownUid) {
  var out = []
  if (!Array.isArray(inhibitors)) return out
  for (var i = 0; i < inhibitors.length; i++) {
    var e = inhibitors[i]
    if (!Array.isArray(e) || e.length < 4) continue
    var what = String(e[0]).split(":")
    if (what.indexOf("handle-lid-switch") === -1) continue
    if (String(e[3]) === "delay") continue
    var pid = Number(e[5]) || 0
    var own = String(e[1]) === OWN_WHO && ownUid !== undefined && ownUid >= 0 && Number(e[4]) === ownUid
    if (own && ownPid > 0 && pid === ownPid) continue
    out.push({
      who: own ? "Laptop Lid" : String(e[1]),
      why: own ? "left by an earlier shell, releasing" : String(e[2]),
      pid: pid,
      stray: own
    })
  }
  return out
}

function strayHolderCount(holders) {
  var n = 0
  for (var i = 0; i < (holders || []).length; i++) if (holders[i].stray) n++
  return n
}

// The lid actions a mode leaves to logind: the power half(s) in which the
// plugin steps aside. "ac" lets go on battery, "battery" on external power,
// "suspend" on both, "awake" never. Each entry is lidAction()'s answer for
// that half plus the half it is for.
function releaseActions(mode, cfg) {
  var halves = []
  if (mode === "ac") halves = [false]
  else if (mode === "battery") halves = [true]
  else if (mode === "suspend") halves = [false, true]
  var out = []
  for (var i = 0; i < halves.length; i++) {
    var r = lidAction(cfg, halves[i])
    out.push({ action: r.action, source: r.source, externalPower: halves[i] })
  }
  return out
}

// The first released half in which logind would not sleep, or null. That is
// the half of the mode the system config breaks.
function policyConflict(mode, cfg) {
  var actions = releaseActions(mode, cfg)
  for (var i = 0; i < actions.length; i++)
    if (!actionSleeps(actions[i].action)) return actions[i]
  return null
}

// What a lid close does right now: "keep" while any lid inhibitor is
// actually held (ours, confirmed by the helper, or someone else's),
// otherwise logind's own action.
function effectiveAction(held, otherHolderCount, logindAction) {
  if (held || otherHolderCount > 0) return "keep"
  return logindAction
}

// Whether the plugin itself locks as the lid closes. Where Omarchy's own
// lid-close binding is present the plugin gives it a moment first (see
// confirmLockDue). Otherwise it locks on every undocked close, as Omarchy's script
// does: locking ahead of a suspend costs nothing, while deciding from a
// snapshot of who holds the lid could miss a close that keeps running.
// Docking is checked separately.
function pluginShouldLock(lockOnLid, nativeLidLock) {
  return lockOnLid === true && nativeLidLock !== true
}

// Omarchy's lid-close binding is present, but what it runs cannot be read
// back (a Lua binding reports only an id), and a customized binding may not
// lock at all. So the plugin does not take the binding's word for it: shortly
// after an undocked close it asks the lock screen whether the session is
// locked, and locks it itself when it is not.
function confirmLockDue(lockOnLid, nativeLidLock) {
  return lockOnLid === true && nativeLidLock === true
}

// The lock screen's answer to `isLocked`. Anything but a plain "true" - no
// answer, an error, "false" - leaves the session to be locked here.
function sessionConfirmedLocked(reply) {
  return String(reply === undefined || reply === null ? "" : reply).trim() === "true"
}

// After a display is unplugged with the lid still shut, somebody has to lock
// if the close-time lock was skipped for docking and the session stays up:
// without an inhibitor logind would now suspend (and Omarchy's sleep hook
// lock), but with one nothing else will. Omarchy's own lid lock does not fire
// again either, so this applies whichever of the two would have locked.
function shouldLockAfterUndock(lockOnLid, nativeLidLock, effective) {
  return (lockOnLid === true || nativeLidLock === true) && actionStaysUp(effective)
}

// Internal panels are not always eDP: older Intel machines expose LVDS and
// ARM laptops DSI, and names are case-insensitive.
function isInternalOutput(name) {
  var n = String(name).toLowerCase()
  return n.indexOf("edp") === 0 || n.indexOf("lvds") === 0 || n.indexOf("dsi") === 0
}

// Outputs that are not a display anyone sits at: Hyprland's stand-in when
// nothing is connected, and headless outputs (wayvnc, Sunshine, hyprctl output
// create headless). Neither means the laptop is docked.
function isVirtualOutput(name) {
  var n = String(name).toLowerCase()
  return n.indexOf("headless") === 0 || n === "fallback"
}

// hyprctl monitors -j → whether any enabled output is a real external display.
// Undefined when the reply cannot be read, so the caller can choose to keep
// the lock rather than skip it on a failed probe.
function hasExternalOutput(json) {
  var list
  try {
    list = JSON.parse(String(json))
  } catch (e) {
    return undefined
  }
  if (!Array.isArray(list)) return undefined
  for (var i = 0; i < list.length; i++) {
    var m = list[i] || {}
    if (m.disabled === true) continue
    var name = String(m.name || "")
    if (name !== "" && !isInternalOutput(name) && !isVirtualOutput(name)) return true
  }
  return false
}

// Parse state.json. Unknown or malformed fields are dropped, never guessed.
function parseState(text) {
  var parsed
  try {
    parsed = JSON.parse(String(text))
  } catch (e) {
    return {}
  }
  var out = {}
  if (parsed && typeof parsed.mode === "string" && isMode(parsed.mode)) out.mode = parsed.mode
  if (parsed && typeof parsed.lockOnLid === "boolean") out.lockOnLid = parsed.lockOnLid
  return out
}

// ---------- words ----------

function modeTitle(m) {
  if (m === "awake") return "Keep running"
  if (m === "ac") return "Keep running on AC"
  if (m === "battery") return "Keep running on battery"
  return "Suspend"
}

function modeSubtitle(m) {
  if (m === "awake") return "Awake with the lid shut, battery or AC"
  if (m === "ac") return "Suspends on battery - safe in a bag"
  if (m === "battery") return "Suspends whenever it is plugged in"
  return "Stock behaviour: closing the lid suspends"
}

// Bare infinitives, so every sentence can be built from one table.
function actionVerb(a) {
  if (a === "keep") return "keep it running"
  if (a === "suspend") return "suspend"
  if (a === "hibernate") return "hibernate"
  if (a === "hybrid-sleep") return "hybrid sleep"
  if (a === "suspend-then-hibernate") return "suspend, then hibernate"
  if (a === "sleep") return "sleep"
  if (a === "lock") return "only lock the screen"
  if (a === "poweroff") return "power the machine off"
  if (a === "reboot" || a === "soft-reboot") return "reboot"
  if (a === "kexec") return "reboot via kexec"
  if (a === "halt") return "halt"
  if (a === "ignore") return "do nothing"
  return "do " + a
}
