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

test("mode table", () => {
  const rows = [
    ["awake", false, true], ["awake", true, true],
    ["ac", false, true], ["ac", true, false],
    ["battery", false, false], ["battery", true, true],
    ["suspend", false, false], ["suspend", true, false],
  ]
  for (const [mode, onBattery, want] of rows)
    assert.strictEqual(P.shouldInhibit(mode, onBattery), want, mode + " onBattery=" + onBattery)
})

// The 1.0.0-1.1.2 bug end to end: the inputs this laptop reported
// (logind: no external power; UPower: on battery, discharging) must release
// an AC-only policy.
test("AC-only releases on battery with the reported inputs", () => {
  const onBattery = P.runningOnBattery(true, false, true, true)
  assert.strictEqual(P.shouldInhibit("ac", onBattery), false)
  assert.strictEqual(P.shouldInhibit("battery", onBattery), true)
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

test("effective action", () => {
  assert.strictEqual(P.effectiveAction(true, 0, "suspend"), "keep")
  assert.strictEqual(P.effectiveAction(false, 1, "suspend"), "keep")
  assert.strictEqual(P.effectiveAction(false, 0, "suspend"), "suspend")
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
})
test("conflicts are judged on the half a mode lets go", () => {
  const acIgnore = { HandleLidSwitch: "suspend", HandleLidSwitchExternalPower: "ignore", HandleLidSwitchDocked: "ignore", Docked: false }
  // AC-only lets go on battery, where HandleLidSwitch=suspend applies: fine,
  // even while plugged in where the external-power action is ignore.
  assert.strictEqual(P.policyConflict("ac", acIgnore), null)
  // Battery-only lets go on AC, where ignore applies: broken.
  same(P.policyConflict("battery", acIgnore), { action: "ignore", source: "HandleLidSwitchExternalPower", externalPower: true })
  same(P.policyConflict("suspend", acIgnore), { action: "ignore", source: "HandleLidSwitchExternalPower", externalPower: true })
  assert.strictEqual(P.policyConflict("awake", { HandleLidSwitch: "ignore" }), null)
  const batteryIgnore = { HandleLidSwitch: "ignore", HandleLidSwitchExternalPower: "suspend" }
  same(P.policyConflict("ac", batteryIgnore), { action: "ignore", source: "HandleLidSwitch", externalPower: false })
  assert.strictEqual(P.policyConflict("battery", batteryIgnore), null)
  same(P.policyConflict("ac", { HandleLidSwitch: "suspend", Docked: true }), { action: "ignore", source: "HandleLidSwitchDocked", externalPower: false })
})

test("external output detection", () => {
  assert.strictEqual(P.hasExternalOutput('[{"name":"eDP-1"}]'), false)
  assert.strictEqual(P.hasExternalOutput('[{"name":"eDP-1"},{"name":"HDMI-A-1"}]'), true)
  assert.strictEqual(P.hasExternalOutput('[{"name":"LVDS-1"},{"name":"DSI-1"}]'), false)
  assert.strictEqual(P.hasExternalOutput('[{"name":"eDP-1"},{"name":"DP-2","disabled":true}]'), false)
  assert.strictEqual(P.hasExternalOutput("not json"), undefined)
  assert.strictEqual(P.hasExternalOutput('[{"name":"eDP-1"},{"name":"HEADLESS-2"},{"name":"FALLBACK"}]'), false)
})

test("state parsing drops what it does not know", () => {
  same(P.parseState('{"mode":"ac","lockOnLid":false}'), { mode: "ac", lockOnLid: false })
  same(P.parseState('{"mode":"bogus","lockOnLid":"yes"}'), {})
  same(P.parseState("{"), {})
})

console.log(passed + " passed" + (process.exitCode ? ", some FAILED" : ""))
