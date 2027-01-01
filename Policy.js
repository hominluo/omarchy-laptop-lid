.pragma library

// The plugin's decisions, as plain functions of their inputs. Service.qml
// feeds them live values and the panel reads the results; nothing here
// touches QML, so the rules can be checked with node (see tests/policy.test.js).

// What the lid may do on one power source. "system" leaves it to whatever
// Omarchy and logind are set to, which is also what a fresh install does.
var CHOICES = ["sleep", "awake", "system"]

// Battery levels at which a laptop kept awake on battery goes to sleep
// after all. 0 turns that off.
var FLOORS = [0, 10, 20, 30]
// Once the floor is reached the level has to climb this far above it before
// staying awake counts again, so a reading that wobbles cannot flap.
var FLOOR_MARGIN = 3

// The four modes of 1.x, as a pair of choices. Still accepted by `ctl mode`
// and read from a 1.x state file.
var MODES = {
  awake: { ac: "awake", battery: "awake" },
  ac: { ac: "awake", battery: "sleep" },
  battery: { ac: "sleep", battery: "awake" },
  suspend: { ac: "sleep", battery: "sleep" },
  system: { ac: "system", battery: "system" }
}
var OWN_WHO = "Omarchy lid policy"

// Lid actions that put the machine to sleep. "ignore" leaves it awake, "lock"
// only locks the screen, and poweroff/reboot/halt/kexec take it down.
var SLEEP_ACTIONS = ["suspend", "hibernate", "hybrid-sleep", "suspend-then-hibernate", "sleep"]

function isChoice(c) {
  return CHOICES.indexOf(c) !== -1
}

function isFloor(n) {
  return FLOORS.indexOf(n) !== -1
}

function modeChoices(m) {
  return Object.prototype.hasOwnProperty.call(MODES, m) ? MODES[m] : null
}

// The 1.x name for a pair of choices, or "custom" when it has none.
function modeName(ac, battery) {
  for (var m in MODES) if (MODES[m].ac === ac && MODES[m].battery === battery) return m
  return "custom"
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

// The choice that applies now. "Stay awake next time" outranks both.
function currentChoice(ac, battery, next, onBattery) {
  if (next === true) return "awake"
  return onBattery ? battery : ac
}

// Whether the battery is too low to keep a shut laptop running. wasHit is the
// previous answer (see FLOOR_MARGIN). An unknown level never counts as low.
function floorHit(wasHit, floor, onBattery, percent) {
  if (!(floor > 0) || onBattery !== true || !(percent >= 0)) return false
  return percent <= floor || (wasHit === true && percent < floor + FLOOR_MARGIN)
}

// Whether to hold logind's lid inhibitor.
function shouldInhibit(choice, lowBattery) {
  return choice === "awake" && lowBattery !== true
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

// How to sleep when the plugin has to ask for it: the way this machine's lid
// action sleeps, where that is a sleep at all, else a plain suspend.
function sleepAction(cfg) {
  var a = (cfg || {}).HandleLidSwitch
  return actionSleeps(a) ? a : "suspend"
}

function wantsSleep(choice, lowBattery) {
  return choice === "sleep" || (choice === "awake" && lowBattery === true)
}

// Whether a close has to be turned into a sleep by the plugin. An inhibitor
// can only stop logind from acting, never make it act, and Omarchy tells
// logind to ignore the lid on external power (30-lid-external-power.conf,
// for docked laptops whose display drops out for a moment). So where sleep is
// wanted and logind would leave the machine up, the plugin asks for the sleep
// itself - never with a display connected, which is what that setting is for.
function needsOwnSleep(choice, lowBattery, externalPower, cfg, docked) {
  if (docked === true || !wantsSleep(choice, lowBattery)) return false
  return actionStaysUp(lidAction(cfg, externalPower).action)
}

// What a lid close comes to on one power source: "keep" or an action.
function outcome(choice, lowBattery, externalPower, cfg, docked) {
  if (shouldInhibit(choice, lowBattery)) return "keep"
  if (needsOwnSleep(choice, lowBattery, externalPower, cfg, docked)) return sleepAction(cfg)
  return lidAction(cfg, externalPower).action
}

// The power source on which sleep was chosen but logind would take the
// machine down instead, or null. Everything else the plugin can deliver.
function policyConflict(ac, battery, cfg) {
  var halves = [[battery, false], [ac, true]]
  for (var i = 0; i < halves.length; i++) {
    if (halves[i][0] !== "sleep") continue
    var r = lidAction(cfg, halves[i][1])
    if (!actionSleeps(r.action) && !actionStaysUp(r.action))
      return { action: r.action, source: r.source, externalPower: halves[i][1] }
  }
  return null
}

// What a lid close does right now: "keep" while any lid inhibitor is
// actually held (ours, confirmed by the helper, or someone else's). While
// ours is wanted but not granted, logind's own action is the honest answer.
function effectiveAction(held, otherHolderCount, choice, lowBattery, externalPower, cfg, docked) {
  if (held || otherHolderCount > 0) return "keep"
  if (shouldInhibit(choice, lowBattery)) return lidAction(cfg, externalPower).action
  return outcome(choice, lowBattery, externalPower, cfg, docked)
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
// again either, so this applies whichever of the two would have locked. A
// sleep the plugin still has to ask for is a minute away, so that locks too.
function shouldLockAfterUndock(lockOnLid, nativeLidLock, effective, ownSleep) {
  return (lockOnLid === true || nativeLidLock === true) && (actionStaysUp(effective) || ownSleep === true)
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

function isExternalOutput(name) {
  var n = String(name || "")
  return n !== "" && !isInternalOutput(n) && !isVirtualOutput(n)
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
    if (isExternalOutput(m.name)) return true
  }
  return false
}

// Parse state.json, of this version or 1.x. Unknown or malformed fields are
// dropped, never guessed.
function parseState(text) {
  var parsed
  try {
    parsed = JSON.parse(String(text))
  } catch (e) {
    return {}
  }
  var out = {}
  if (!parsed || typeof parsed !== "object") return out
  var old = typeof parsed.mode === "string" ? modeChoices(parsed.mode) : null
  if (isChoice(parsed.ac)) out.ac = parsed.ac
  else if (old) out.ac = old.ac
  if (isChoice(parsed.battery)) out.battery = parsed.battery
  else if (old) out.battery = old.battery
  if (isFloor(parsed.batteryFloor)) out.batteryFloor = parsed.batteryFloor
  if (typeof parsed.next === "boolean") out.next = parsed.next
  if (typeof parsed.nextClosed === "boolean") out.nextClosed = parsed.nextClosed
  if (typeof parsed.lockOnLid === "boolean") out.lockOnLid = parsed.lockOnLid
  return out
}

// `mode` is there for 1.x, should someone go back to it.
function formatState(s) {
  var out = {
    version: 2, ac: s.ac, battery: s.battery, batteryFloor: s.batteryFloor,
    next: s.next, nextClosed: s.nextClosed, lockOnLid: s.lockOnLid
  }
  var mode = modeName(s.ac, s.battery)
  if (mode !== "custom" && mode !== "system") out.mode = mode
  return JSON.stringify(out)
}

// "Stay awake next time" lasts for one close: armed until the lid shuts,
// over when it opens again. Written down, so a shell restart in between does
// not lose it. Returns the new { next, nextClosed }.
function advanceNext(next, nextClosed, lidClosed) {
  if (next !== true) return { next: false, nextClosed: false }
  if (lidClosed) return { next: true, nextClosed: true }
  return nextClosed ? { next: false, nextClosed: false } : { next: true, nextClosed: false }
}

// ---------- words ----------

// The i18n key for what an action does to the laptop.
function actionKey(a) {
  if (a === "keep" || a === "ignore") return "awake"
  if (a === "lock") return "lock"
  if (actionSleeps(a)) return "sleep"
  if (a === "poweroff" || a === "halt") return "off"
  return "restart"
}

// What an action looks like. The bar, the panel's top line and the buttons
// share these, so the same shape always means the same thing: laptop (stays
// awake), zzz (sleeps), lock, power, restart.
function actionGlyph(a) {
  var key = actionKey(a)
  if (key === "awake") return "\u{F0322}"
  if (key === "sleep") return "\u{F04B2}"
  if (key === "lock") return "\u{F033E}"
  if (key === "off") return "\u{F0425}"
  return "\u{F0709}"
}
