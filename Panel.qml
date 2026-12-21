import QtQuick
import Quickshell
import qs.Ui
import qs.Commons
import qs.Commons as Commons
import "Policy.js" as Policy

// The bar cell and its panel. The bar builds one of these per monitor, so it
// owns nothing: mode, inhibitor, lid watcher and logind state all live in
// Service.qml, found through bar.shell.serviceFor(). Every copy reads the same
// service, so a choice made on any screen is the choice on all of them.
Panel {
  id: root
  moduleName: "io.github.hominluo.lid"
  ipcTarget: "io.github.hominluo.lid"

  property var service: null

  function bindService() {
    if (root.service || !root.bar || !root.bar.shell || typeof root.bar.shell.serviceFor !== "function") return
    var found = root.bar.shell.serviceFor(root.moduleName)
    if (found) root.service = found
  }

  onBarChanged: root.bindService()

  // The service may not exist yet when the bar builds its widgets; it does a
  // moment later. Stop asking once it is there.
  Timer {
    interval: 250
    repeat: true
    running: root.service === null
    onTriggered: root.bindService()
  }

  // ---------- the service's state, with safe values until it is bound ----------

  readonly property bool ready: root.service !== null
  readonly property string mode: ready ? service.mode : "suspend"
  readonly property bool lockOnLid: ready ? service.lockOnLid : true
  readonly property bool nativeLidLock: ready && service.nativeLidLock
  readonly property bool requested: ready && service.shouldInhibit
  readonly property bool held: ready && service.inhibitHeld
  readonly property bool pending: ready && service.inhibitPending
  readonly property string effective: ready ? service.effectiveAction : "suspend"
  readonly property var otherHolders: ready ? service.otherHolders : []

  readonly property color hoverFill: bar
    ? Style.hoverFillFor(bar.foreground, Commons.Color.accent)
    : Style.hoverFillFor(Commons.Color.foreground, Commons.Color.accent)
  readonly property color selectedFill: bar
    ? Style.selectedFillFor(bar.foreground, Commons.Color.accent)
    : Style.selectedFillFor(Commons.Color.foreground, Commons.Color.accent)
  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color dim: Qt.darker(root.foreground, 1.5)
  readonly property string fontFamily: root.bar ? root.bar.fontFamily : Style.font.family

  // ---------- presentation ----------

  // Outline glyphs on purpose: the filled battery and laptop-off codepoints
  // collapse into blobs at the row's 14 px. The bar, the panel header and the
  // mode's row wear the same glyph, so a mode is one shape everywhere. Colour
  // carries no meaning: the bar's active colour is the urgent red.
  function modeGlyph(m) {
    if (m === "awake") return "󰌢"
    if (m === "ac") return "󰚥"
    if (m === "battery") return "󰂎"
    return "󰒲"
  }

  function holderText(h) {
    return h.why !== "" ? h.who + " (" + h.why + ")" : h.who
  }

  function heroTitle() {
    if (!root.ready) return "Starting the lid service…"
    return "Closing the lid will " + Policy.actionVerb(root.effective)
  }

  function heroMeta() {
    if (!root.ready) return ""
    var s = root.service
    var bits = []
    if (!s.batteryPresent) {
      bits.push(s.externalPower ? "Plugged in" : "No battery detected")
    } else {
      bits.push(s.runningOnBattery ? "On battery" : "On AC")
      if (s.batteryPercent >= 0) bits.push(s.batteryPercent + "%")
    }
    if (s.lidSeen) bits.push(s.lidClosed ? "lid shut" : "lid open")
    if (s.docked) bits.push("docked")
    return bits.join("  ·  ")
  }

  function barTooltip() {
    if (!root.ready) return "Laptop Lid · starting"
    var text = Policy.modeTitle(root.mode) + " · lid close will " + Policy.actionVerb(root.effective)
    if (root.pending) text += " (inhibitor not held yet)"
    return text
  }

  // Requested but not granted: say so instead of promising "keep running".
  function pendingMessage() {
    var s = root.service
    var msg = Policy.modeTitle(root.mode) + " is selected, but logind has not granted the lid inhibitor"
    if (s.lastError !== "") msg += ": " + s.lastError
    return msg + (s.failures > 0 ? ". Retrying every few seconds." : ". Waiting for it.")
  }

  function holdersMessage() {
    var names = root.otherHolders.map(root.holderText).join(", ")
    if (root.held) return "Also holding the lid: " + names + "."
    return names + " is keeping the machine awake on lid close for now, whatever the mode here says."
  }

  // Docked is the common case and has a different remedy from a drop-in, so
  // name the setting that is actually in force.
  // The conflict is about the power half where the mode steps aside, which
  // need not be the one the machine is on right now.
  function conflictMessage() {
    var c = root.service.policyConflict
    if (!c) return ""
    var verb = Policy.actionVerb(c.action)
    if (c.source === "HandleLidSwitchDocked")
      return "A dock or external display is connected, so logind uses its docked action and "
        + "a lid close will " + verb + " (HandleLidSwitchDocked, ignore by default). "
        + "This is stock logind behaviour, not a fault: unplug the display, or set "
        + "HandleLidSwitchDocked, if the suspend modes should apply while docked."
    var half = c.externalPower ? "plugged in" : "on battery"
    return Policy.modeTitle(root.mode) + " leaves the lid to logind " + half + ", and there logind's "
      + c.source + " setting makes a lid close " + verb + " instead of sleeping. A drop-in in "
      + "/etc/systemd/logind.conf.d outranks this plugin - a leftover 30-lid-ignore.conf "
      + "is the usual one. Remove it and reload systemd-logind."
  }

  function lockRowSubtitle() {
    if (root.nativeLidLock) return "Omarchy locks on lid close"
    if (root.lockOnLid) return "Locks as the lid closes, unless a display is attached"
    return "Off: a closed lid that keeps running stays unlocked"
  }

  function statusLine() {
    if (!root.ready) return ""
    var s = root.service
    var state = root.held ? "held" : (root.requested ? "requested" : "released")
    var text = "inhibitor " + state
    if (s.pluginMayLock) text += "  ·  locks on close"
    return text
  }

  onOpenedChanged: {
    if (!root.opened || !root.ready) return
    root.service.refresh()
    root.service.probeNativeLock()
  }

  // While the panel is open, keep its numbers fresh whatever the mode.
  Timer {
    interval: 5000
    repeat: true
    running: root.opened && root.ready
    onTriggered: root.service.refresh()
  }

  // ---------- bar item ----------

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.modeGlyph(root.mode)
    active: false
    tooltipText: root.barTooltip()
    onPressed: root.toggle()
  }

  // ---------- panel ----------

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(380))
    contentHeight: panel.fittedContentHeight(panelColumn.implicitHeight)

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onCloseRequested: root.close()

      Column {
        id: panelColumn
        width: parent.width
        spacing: Style.space(14)

        // ---------- Hero ----------
        Row {
          width: parent.width
          spacing: Style.space(14)

          Text {
            textFormat: Text.PlainText
            text: root.modeGlyph(root.mode)
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.display
            anchors.verticalCenter: parent.verticalCenter
          }

          Column {
            width: parent.width - Style.space(14) - Style.font.display
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)

            Text {
              textFormat: Text.PlainText
              text: root.heroTitle()
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.title
              font.bold: true
              elide: Text.ElideRight
              width: parent.width
            }

            Text {
              textFormat: Text.PlainText
              visible: text !== ""
              text: root.heroMeta()
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              elide: Text.ElideRight
              width: parent.width
            }
          }
        }

        // ---------- Mechanism ----------
        PanelSeparator { foreground: root.foreground }

        Column {
          width: parent.width
          spacing: Style.space(6)

          PanelSectionHeader {
            text: "WHEN THE LID CLOSES"
            foreground: root.foreground
            fontFamily: root.fontFamily
          }

          Repeater {
            model: Policy.MODES

            ChoiceRow {
              required property string modelData
              width: parent.width
              glyph: root.modeGlyph(modelData)
              title: Policy.modeTitle(modelData)
              subtitle: Policy.modeSubtitle(modelData)
              active: root.mode === modelData
              enabled: root.ready
              onPicked: if (root.ready) root.service.setMode(modelData)
            }
          }
        }

        // ---------- Screen ----------
        PanelSeparator { foreground: root.foreground }

        Column {
          width: parent.width
          spacing: Style.space(6)

          PanelSectionHeader {
            text: "SCREEN"
            foreground: root.foreground
            fontFamily: root.fontFamily
          }

          Item {
            width: parent.width
            implicitHeight: Math.max(lockLabels.implicitHeight, lockSwitch.implicitHeight) + Style.space(6)
            opacity: root.nativeLidLock ? 0.6 : 1.0

            // Same glyph column as the mode rows, so the lock row lines up.
            Text {
              id: lockGlyph
              textFormat: Text.PlainText
              text: root.lockOnLid || root.nativeLidLock ? "󰌾" : "󰌿"
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.title
              width: Style.space(22)
              horizontalAlignment: Text.AlignHCenter
              anchors.left: parent.left
              anchors.leftMargin: Style.space(6)
              anchors.verticalCenter: parent.verticalCenter
            }

            Column {
              id: lockLabels
              anchors.left: lockGlyph.right
              anchors.leftMargin: Style.space(8)
              anchors.right: parent.right
              anchors.rightMargin: lockSwitch.width + Style.space(12)
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(1)

              Text {
                textFormat: Text.PlainText
                text: "Lock screen on lid close"
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                elide: Text.ElideRight
                width: parent.width
              }

              Text {
                textFormat: Text.PlainText
                text: root.lockRowSubtitle()
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                elide: Text.ElideRight
                width: parent.width
              }
            }

            ToggleSwitch {
              id: lockSwitch
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              // With Omarchy's own hook in place the toggle has nothing left
              // to control, so it reports what happens instead of pretending
              // to be a switch. Otherwise it can be set ahead of time, in any
              // mode.
              checked: root.nativeLidLock ? true : root.lockOnLid
              interactive: root.ready && !root.nativeLidLock
              foreground: root.foreground
              onToggled: if (root.ready) root.service.setLockOnLid(!root.lockOnLid)
            }
          }
        }

        // ---------- Diagnostics ----------
        Column {
          width: parent.width
          spacing: Style.space(6)

          PanelSeparator {
            foreground: root.foreground
            visible: root.ready && (root.pending || root.service.policyConflicts || root.otherHolders.length > 0)
          }

          // Requested is not held: never promise "keep running" before
          // logind has granted the lock.
          Text {
            textFormat: Text.PlainText
            visible: root.pending
            width: parent.width
            wrapMode: Text.WordWrap
            text: root.pending ? root.pendingMessage() : ""
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: true
          }

          // Someone else's lid inhibitor outranks every mode that suspends.
          Text {
            textFormat: Text.PlainText
            visible: root.otherHolders.length > 0
            width: parent.width
            wrapMode: Text.WordWrap
            text: root.otherHolders.length > 0 ? root.holdersMessage() : ""
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }

          // The one thing an inhibitor cannot do is outrank the system policy:
          // if logind would ignore the lid - or only lock, or power off - every
          // mode that expects logind to suspend is wrong, not only Suspend but
          // also the unplugged half of "AC" and the plugged half of "Battery".
          Text {
            textFormat: Text.PlainText
            visible: root.ready && root.service.policyConflicts
            width: parent.width
            wrapMode: Text.WordWrap
            text: visible ? root.conflictMessage() : ""
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: true
          }

          // Heat and drain are the real cost of an awake closed lid; say so
          // in the state where it applies instead of a permanent nag.
          Text {
            textFormat: Text.PlainText
            visible: root.held && root.service.runningOnBattery
            width: parent.width
            wrapMode: Text.WordWrap
            text: "On battery with the lid shut it keeps drawing power and warming up. "
              + "Keep running on AC is the safe mode for a bag."
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }

          Text {
            textFormat: Text.PlainText
            visible: text !== ""
            width: parent.width
            wrapMode: Text.WordWrap
            text: root.statusLine()
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
        }
      }
    }
  }

  // A selectable row, styled like the audio panel's device rows.
  component ChoiceRow: CursorSurface {
    id: choice
    required property string glyph
    required property string title
    required property string subtitle
    required property bool active
    signal picked()

    current: active
    foreground: root.foreground
    fill: root.hoverFill
    currentFill: root.selectedFill
    implicitHeight: choiceInner.implicitHeight + Style.spacing.xl

    Row {
      id: choiceInner
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(6)
      anchors.rightMargin: Style.space(6)
      spacing: Style.space(8)

      Text {
        textFormat: Text.PlainText
        text: choice.glyph
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.title
        width: Style.space(22)
        horizontalAlignment: Text.AlignHCenter
        anchors.verticalCenter: parent.verticalCenter
      }

      Column {
        width: parent.width - Style.space(22) - Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(1)

        Text {
          textFormat: Text.PlainText
          text: choice.title
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          font.bold: choice.active
          elide: Text.ElideRight
          width: parent.width
        }

        Text {
          textFormat: Text.PlainText
          visible: choice.subtitle !== ""
          text: choice.subtitle
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
          width: parent.width
        }
      }
    }

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: choice.hasCursor = true
      onExited: choice.hasCursor = false
      onClicked: choice.picked()
    }
  }
}
