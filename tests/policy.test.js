// node tests/policy.test.js
//
// Policy.js is a QML JavaScript library (".pragma library"), so it is loaded
// here as plain script text with the pragma line dropped.
const fs = require("fs")
const path = require("path")
const vm = require("vm")
const assert = require("assert")

const source = fs.readFileSync(path.join(__dirname, "..", "Policy.js"), "utf8")
  .replace(/^\.pragma library\s*$/m, "")
const P = {}
vm.createContext(P)
vm.runInContext(source, P)

// Objects built inside the vm context carry its prototypes, which
// deepStrictEqual treats as different; compare their JSON instead.
function same(actual, expected, message) {
  assert.strictEqual(JSON.stringify(actual), JSON.stringify(expected), message)
}

let passed = 0
function test(name, fn) {
  try {
    fn()
    passed++
  } catch (e) {
    console.error("FAIL " + name + "\n  " + e.message)
    process.exitCode = 1
  }
}

test("logind decides even when the pack reports discharging", () => {
  assert.strictEqual(P.runningOnBattery(true, true, false, true), false)
})
test("without logind a discharging pack means battery", () => {
  assert.strictEqual(P.runningOnBattery(false, true, false, true), true)
})
test("logind external power off means on battery", () => {
  assert.strictEqual(P.runningOnBattery(true, false, false, false), true)
})
test("logind external power on means on AC", () => {
  assert.strictEqual(P.runningOnBattery(true, true, true, false), false)
})
test("UPower is the fallback without logind", () => {
  assert.strictEqual(P.runningOnBattery(false, true, true, false), true)
  assert.strictEqual(P.runningOnBattery(false, false, false, false), false)
})
test("a logind that cannot answer never reads as AC by accident", () => {
  assert.strictEqual(P.runningOnBattery(true, undefined, false, false), true)
})

test("the choice that applies, and when the lid is held", () => {
  assert.strictEqual(P.currentChoice("awake", "sleep", false, false), "awake")
  assert.strictEqual(P.currentChoice("awake", "sleep", false, true), "sleep")
  assert.strictEqual(P.currentChoice("sleep", "system", true, true), "awake")
  assert.strictEqual(P.shouldInhibit("awake", false), true)
  for (const [c, low] of [["awake", true], ["sleep", false], ["system", false], ["system", true]])
    assert.strictEqual(P.shouldInhibit(c, low), false, c + " low=" + low)
})

test("1.x modes map to choices and back", () => {
  same(P.modeChoices("ac"), { ac: "awake", battery: "sleep" })
  assert.strictEqual(P.modeChoices("bogus"), null)
  assert.strictEqual(P.modeChoices("constructor"), null)
  for (const m of ["awake", "ac", "battery", "suspend", "system"]) {
    const c = P.modeChoices(m)
    assert.strictEqual(P.modeName(c.ac, c.battery), m)
  }
  assert.strictEqual(P.modeName("system", "awake"), "custom")
})

// The 1.0.0-1.1.2 bug end to end: the inputs this laptop reported
// (logind: no external power; UPower: on battery, discharging) must release
// a laptop kept awake on AC only.
test("awake on AC only releases on battery with the reported inputs", () => {
  const onBattery = P.runningOnBattery(true, false, true, true)
  assert.strictEqual(P.shouldInhibit(P.currentChoice("awake", "sleep", false, onBattery), false), false)
  assert.strictEqual(P.shouldInhibit(P.currentChoice("sleep", "awake", false, onBattery), false), true)
})

test("battery floor", () => {
  assert.strictEqual(P.floorHit(false, 10, true, 11), false)
  assert.strictEqual(P.floorHit(false, 10, true, 10), true)
  // A wobble does not undo it, a real climb does, and so does the charger.
  assert.strictEqual(P.floorHit(true, 10, true, 12), true)
  assert.strictEqual(P.floorHit(true, 10, true, 13), false)
  assert.strictEqual(P.floorHit(true, 10, false, 5), false)
  // Off, and an unknown level.
  assert.strictEqual(P.floorHit(false, 0, true, 1), false)
  assert.strictEqual(P.floorHit(false, 10, true, -1), false)
  assert.strictEqual(P.floorHit(false, 10, true, NaN), false)
})

test("lid action resolution order", () => {
  const cfg = { HandleLidSwitch: "suspend", HandleLidSwitchExternalPower: "", HandleLidSwitchDocked: "ignore", Docked: false }
  same(P.lidAction(cfg, false), { action: "suspend", source: "HandleLidSwitch" })
  same(P.lidAction(cfg, true), { action: "suspend", source: "HandleLidSwitch" })
  same(P.lidAction(Object.assign({}, cfg, { HandleLidSwitchExternalPower: "lock" }), true),
    { action: "lock", source: "HandleLidSwitchExternalPower" })
  same(P.lidAction(Object.assign({}, cfg, { HandleLidSwitchExternalPower: "lock" }), false),
    { action: "suspend", source: "HandleLidSwitch" })
  same(P.lidAction(Object.assign({}, cfg, { Docked: true }), true),
    { action: "ignore", source: "HandleLidSwitchDocked" })
  same(P.lidAction({}, false), { action: "suspend", source: "HandleLidSwitch" })
})

test("sleep classification", () => {
  for (const a of ["suspend", "hibernate", "hybrid-sleep", "suspend-then-hibernate", "sleep"])
    assert.strictEqual(P.actionSleeps(a), true, a)
  for (const a of ["ignore", "lock", "poweroff", "reboot", "halt", "kexec", "keep"])
    assert.strictEqual(P.actionSleeps(a), false, a)
})

const probe = [
  'P {"type":"s","data":"suspend"}',
  'P {"type":"s","data":""}',
  'P {"type":"s","data":"ignore"}',
  'P {"type":"b","data":false}',
  'P {"type":"b","data":true}',
  'P {"type":"b","data":false}',
  'I {"type":"a(ssssuu)","data":[[["sleep","Omarchy","Lock screen before suspend","delay",1000,1],' +
    '["handle-lid-switch","Omarchy lid policy","Lid-close behavior chosen from the bar","block",1000,2],' +
    '["handle-lid-switch","Omarchy","External display in use","block",1000,3],' +
    '["sleep:handle-lid-switch","Presenter","Slides","block",1000,4],' +
    '["handle-lid-switch","Watcher","delay only","delay",1000,5],' +
    '["handle-lid-switch","Weak","weak block","block-weak",1000,6],' +
    '["handle-lid-switch","Omarchy lid policy","Lid-close behavior chosen from the bar","block",1000,7],' +
    '["handle-lid-switch","Omarchy lid policy","Lid-close behavior chosen from the bar","block",1001,8]]]}',
  'U 1000',
].join("\n")
const names = ["HandleLidSwitch", "HandleLidSwitchExternalPower", "HandleLidSwitchDocked", "Docked", "OnExternalPower", "LidClosed"]

test("logind probe parses properties in order", () => {
  const r = P.parseLogindProbe(probe, names)
  assert.strictEqual(r.parsedAny, true)
  assert.strictEqual(r.properties.HandleLidSwitch, "suspend")
  assert.strictEqual(r.properties.HandleLidSwitchExternalPower, "")
  assert.strictEqual(r.properties.Docked, false)
  assert.strictEqual(r.properties.OnExternalPower, true)
  assert.strictEqual(r.inhibitors.length, 8)
  assert.strictEqual(r.uid, 1000)
})

test("empty probe parses to nothing", () => {
  const r = P.parseLogindProbe("", names)
  assert.strictEqual(r.parsedAny, false)
  assert.strictEqual(r.inhibitors, null)
})

test("other lid holders: block and block-weak count, delay and our current pid do not", () => {
  const r = P.parseLogindProbe(probe, names)
  const others = P.otherLidHolders(r.inhibitors, 2, 1000)
  same(others.map(o => o.who + (o.stray ? "*" : "")), ["Omarchy", "Presenter", "Weak", "Laptop Lid*", "Omarchy lid policy"])
  assert.strictEqual(P.strayHolderCount(others), 1)
})
test("with no inhibitor of our own, every own entry is a stray", () => {
  const r = P.parseLogindProbe(probe, names)
  assert.strictEqual(P.strayHolderCount(P.otherLidHolders(r.inhibitors, 0, 1000)), 2)
})
test("another user's Laptop Lid is never our stray", () => {
  const r = P.parseLogindProbe(probe, names)
  assert.strictEqual(P.strayHolderCount(P.otherLidHolders(r.inhibitors, 0, 1001)), 1)
  assert.strictEqual(P.strayHolderCount(P.otherLidHolders(r.inhibitors, 0, -1)), 0)
})

// What Omarchy 4.6 ships.
const omarchy = { HandleLidSwitch: "suspend", HandleLidSwitchExternalPower: "ignore", HandleLidSwitchDocked: "ignore", Docked: false }

test("sleep on AC is asked for by the plugin where logind ignores the lid", () => {
  assert.strictEqual(P.needsOwnSleep("sleep", false, true, omarchy, false), true)
  // logind does it on battery; a display means docked; nobody asked.
  assert.strictEqual(P.needsOwnSleep("sleep", false, false, omarchy, false), false)
  assert.strictEqual(P.needsOwnSleep("sleep", false, true, omarchy, true), false)
  assert.strictEqual(P.needsOwnSleep("system", false, true, omarchy, false), false)
  assert.strictEqual(P.needsOwnSleep("awake", false, true, omarchy, false), false)
  // A low battery turns "awake" into sleep, whoever has to do it.
  assert.strictEqual(P.needsOwnSleep("awake", true, false, { HandleLidSwitch: "ignore" }, false), true)
  assert.strictEqual(P.needsOwnSleep("awake", true, false, omarchy, false), false)
  // Never in place of a shutdown somebody configured.
  assert.strictEqual(P.needsOwnSleep("sleep", false, true, { HandleLidSwitchExternalPower: "poweroff" }, false), false)
})
test("the plugin sleeps the way the lid would", () => {
  assert.strictEqual(P.sleepAction(omarchy), "suspend")
  assert.strictEqual(P.sleepAction({ HandleLidSwitch: "suspend-then-hibernate" }), "suspend-then-hibernate")
  assert.strictEqual(P.sleepAction({ HandleLidSwitch: "ignore" }), "suspend")
  assert.strictEqual(P.sleepAction(undefined), "suspend")
})
test("outcome per power source under Omarchy's defaults", () => {
  const rows = [
    ["awake", true, "keep"], ["awake", false, "keep"],
    ["sleep", true, "suspend"], ["sleep", false, "suspend"],
    ["system", true, "ignore"], ["system", false, "suspend"],
  ]
  for (const [c, ext, want] of rows)
    assert.strictEqual(P.outcome(c, false, ext, omarchy, false), want, c + " external=" + ext)
  assert.strictEqual(P.outcome("sleep", false, true, Object.assign({}, omarchy, { Docked: true }), true), "ignore")
})

test("effective action", () => {
  assert.strictEqual(P.effectiveAction(true, 0, "awake", false, true, omarchy, false), "keep")
  assert.strictEqual(P.effectiveAction(false, 1, "sleep", false, true, omarchy, false), "keep")
  assert.strictEqual(P.effectiveAction(false, 0, "sleep", false, true, omarchy, false), "suspend")
  // Wanted but not granted: logind would act, so never promise "keep".
  assert.strictEqual(P.effectiveAction(false, 0, "awake", false, false, omarchy, false), "suspend")
})

test("plugin locks on close unless Omarchy does or the toggle is off", () => {
  assert.strictEqual(P.pluginShouldLock(true, false), true)
  assert.strictEqual(P.pluginShouldLock(true, true), false)
  assert.strictEqual(P.pluginShouldLock(false, false), false)
  // With Omarchy's binding present the lock is confirmed, not assumed.
  assert.strictEqual(P.confirmLockDue(true, true), true)
  assert.strictEqual(P.confirmLockDue(false, true), false)
  assert.strictEqual(P.confirmLockDue(true, false), false)
  assert.strictEqual(P.sessionConfirmedLocked("true\n"), true)
  for (const reply of ["false", "", "Target not found", undefined, null])
    assert.strictEqual(P.sessionConfirmedLocked(reply), false, String(reply))
})
test("undock with the lid shut locks only when the session stays up", () => {
  assert.strictEqual(P.shouldLockAfterUndock(true, false, "keep"), true)
  assert.strictEqual(P.shouldLockAfterUndock(false, true, "keep"), true)
  assert.strictEqual(P.shouldLockAfterUndock(true, false, "ignore"), true)
  assert.strictEqual(P.shouldLockAfterUndock(true, false, "suspend"), false)
  assert.strictEqual(P.shouldLockAfterUndock(false, false, "keep"), false)
  // The plugin's own sleep comes a minute later: lock now.
  assert.strictEqual(P.shouldLockAfterUndock(true, false, "suspend", true), true)
  assert.strictEqual(P.shouldLockAfterUndock(false, false, "suspend", true), false)
})
test("only an action that takes the machine down conflicts with sleep", () => {
  assert.strictEqual(P.policyConflict("sleep", "sleep", omarchy), null)
  assert.strictEqual(P.policyConflict("sleep", "sleep", { HandleLidSwitch: "lock" }), null)
  const off = { HandleLidSwitch: "suspend", HandleLidSwitchExternalPower: "poweroff" }
  same(P.policyConflict("sleep", "sleep", off), { action: "poweroff", source: "HandleLidSwitchExternalPower", externalPower: true })
  assert.strictEqual(P.policyConflict("awake", "sleep", off), null)
  assert.strictEqual(P.policyConflict("system", "sleep", off), null)
})

test("external output detection", () => {
  assert.strictEqual(P.hasExternalOutput('[{"name":"eDP-1"}]'), false)
  assert.strictEqual(P.hasExternalOutput('[{"name":"eDP-1"},{"name":"HDMI-A-1"}]'), true)
  assert.strictEqual(P.hasExternalOutput('[{"name":"LVDS-1"},{"name":"DSI-1"}]'), false)
  assert.strictEqual(P.hasExternalOutput('[{"name":"eDP-1"},{"name":"DP-2","disabled":true}]'), false)
  assert.strictEqual(P.hasExternalOutput("not json"), undefined)
  assert.strictEqual(P.hasExternalOutput('[{"name":"eDP-1"},{"name":"HEADLESS-2"},{"name":"FALLBACK"}]'), false)
})

test("state: 1.x files carry over, unknown values are dropped", () => {
  same(P.parseState('{"mode":"ac","lockOnLid":false}'), { ac: "awake", battery: "sleep", lockOnLid: false })
  same(P.parseState('{"mode":"suspend","lockOnLid":true}'), { ac: "sleep", battery: "sleep", lockOnLid: true })
  same(P.parseState('{"mode":"bogus","lockOnLid":"yes","batteryFloor":7,"next":1}'), {})
  for (const bad of ["{", "", "null", "[]", "3"]) same(P.parseState(bad), {}, bad)
})
test("state: round trip, and 1.x can still read it", () => {
  const s = { ac: "sleep", battery: "awake", batteryFloor: 20, next: true, nextClosed: false, lockOnLid: false }
  same(P.parseState(P.formatState(s)), s)
  assert.strictEqual(JSON.parse(P.formatState(s)).mode, "battery")
  assert.strictEqual(JSON.parse(P.formatState(Object.assign({}, s, { ac: "system" }))).mode, undefined)
})
test("stay awake next time lasts for one close", () => {
  same(P.advanceNext(true, false, false), { next: true, nextClosed: false })
  same(P.advanceNext(true, false, true), { next: true, nextClosed: true })
  same(P.advanceNext(true, true, true), { next: true, nextClosed: true })
  same(P.advanceNext(true, true, false), { next: false, nextClosed: false })
  same(P.advanceNext(false, true, true), { next: false, nextClosed: false })
})

test("one glyph per kind of outcome", () => {
  const all = ["keep", "suspend", "lock", "poweroff", "reboot"].map(a => P.actionGlyph(a))
  assert.strictEqual(new Set(all).size, 5)
  for (const g of all) assert.strictEqual(Array.from(g).length, 1)
  assert.strictEqual(P.actionGlyph("ignore"), P.actionGlyph("keep"))
  assert.strictEqual(P.actionGlyph("hibernate"), P.actionGlyph("suspend"))
})
// Plugged in with Sleep there and Stay awake on battery: the bar says sleep.
test("the bar icon follows the power source in use", () => {
  const icon = onBattery => {
    const choice = P.currentChoice("sleep", "awake", false, onBattery)
    return P.actionGlyph(P.effectiveAction(P.shouldInhibit(choice, false), 0, choice, false, !onBattery, omarchy, false))
  }
  assert.strictEqual(icon(false), P.actionGlyph("suspend"))
  assert.strictEqual(icon(true), P.actionGlyph("keep"))
})

// Every catalog has English's keys and placeholders, and every key the QML
// asks for exists.
test("translations are complete", () => {
  const dir = path.join(__dirname, "..", "i18n")
  const marks = v => (String(v).match(/%\d/g) || []).sort().join()
  const en = JSON.parse(fs.readFileSync(path.join(dir, "en.json"), "utf8"))
  for (const file of fs.readdirSync(dir)) {
    const cat = JSON.parse(fs.readFileSync(path.join(dir, file), "utf8"))
    same(Object.keys(cat).sort(), Object.keys(en).sort(), file)
    for (const k in en) assert.strictEqual(marks(cat[k]), marks(en[k]), file + " " + k)
  }
  const qml = fs.readFileSync(path.join(__dirname, "..", "Panel.qml"), "utf8")
  for (const m of qml.matchAll(/strings\.t\("([^"]+)"\)/g)) assert.ok(m[1] in en, "missing " + m[1])
  for (const a of ["keep", "ignore", "lock", "suspend", "poweroff", "halt", "reboot", "kexec"])
    for (const p of ["hero.", "tip.", "system."]) assert.ok(p + P.actionKey(a) in en, p + P.actionKey(a))
})

console.log(passed + " passed" + (process.exitCode ? ", some FAILED" : ""))
