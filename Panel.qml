import QtQuick
import Quickshell
import qs.Ui
import qs.Commons
import qs.Commons as Commons
import "Policy.js" as Policy

// The bar cell and its panel. The bar builds one of these per monitor, so it
// owns nothing but its keyboard cursor: choices, inhibitor, lid watcher and
// logind state all live in Service.qml, found through bar.shell.serviceFor().
// Every copy reads the same service, so a pick made on any screen is the pick
// on all of them.
//
// The panel answers one question at the top (what happens if I close it now?)
// and asks two below it: what should happen plugged in, and what on battery.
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

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // ---------- the service's state, with safe values until it is bound ----------

  readonly property bool ready: root.service !== null
  readonly property string acChoice: ready ? service.acChoice : "system"
  readonly property string batteryChoice: ready ? service.batteryChoice : "system"
  readonly property string acOutcome: ready ? service.acOutcome : "suspend"
  readonly property string batteryOutcome: ready ? service.batteryOutcome : "suspend"
  readonly property int batteryFloor: ready ? service.batteryFloor : 0
  readonly property bool next: ready && service.next
  readonly property bool lockOnLid: ready ? service.lockOnLid : true
  readonly property bool runningOnBattery: ready && service.runningOnBattery
  readonly property bool batteryPresent: ready && service.batteryPresent
  readonly property bool lowBattery: ready && service.lowBattery
  readonly property bool docked: ready && service.docked
  readonly property string effective: ready ? service.effectiveAction : "suspend"
  readonly property var otherHolders: ready ? service.otherHolders : []

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color dim: Qt.darker(root.foreground, 1.4)
  readonly property string fontFamily: root.bar ? root.bar.fontFamily : Style.font.family

  // ---------- presentation ----------

  function staysAwake(outcome) { return Policy.actionKey(outcome) === "awake" }

  // Shape tells the cases apart, never colour: the bar's active colour is the
  // urgent red, and a laptop kept awake on purpose is not a fault.
  readonly property string barGlyph: root.next
    ? Policy.glyph(true, true)
    : Policy.glyph(root.staysAwake(root.acOutcome), root.staysAwake(root.batteryOutcome))

  // Every row starts with a glyph in a column of this width, so the labels
  // below each other line up.
  readonly property real glyphColumn: Style.space(24)

  function percent(n) { return Commons.I18n.formatNumber(n) + "%" }

  function heroTitle() {
    if (!root.ready) return strings.t("hero.starting")
    return strings.t("hero." + Policy.actionKey(root.effective))
  }

  function heroMeta() {
    if (!root.ready) return ""
    var source = root.runningOnBattery ? strings.t("source.battery") : strings.t("source.ac")
    return root.batteryPresent && service.batteryPercent >= 0
      ? source + "  ·  " + root.percent(service.batteryPercent) : source
  }

  function barTooltip() {
    if (!root.ready) return strings.t("hero.starting")
    return strings.t("tip." + Policy.actionKey(root.effective)) + "\n"
      + (root.next ? strings.t("tip.nextOff") : strings.t("tip.nextOn"))
  }

  // What the choice comes to, which is not always what its button says: a
  // display, a low battery or a system setting can change it.
  function caption(external) {
    var choice = external ? root.acChoice : root.batteryChoice
    var key = Policy.actionKey(external ? root.acOutcome : root.batteryOutcome)
    if (choice === "system") return strings.t("system." + key)
    if (choice === "awake") return !external && root.lowBattery ? strings.t("caption.low") : strings.t("caption.awake")
    if (key === "sleep") return strings.t("caption.sleep")
    return key === "awake" && root.docked ? strings.t("caption.docked") : strings.t("system." + key)
  }

  // At most a few words each, and only when there is something to say.
  readonly property var notices: {
    var out = []
    if (!root.ready) return out
    var s = root.service
    if (s.inhibitPending)
      out.push({ glyph: "󰀦", text: s.lastError !== ""
        ? strings.t("notice.refused").arg(s.lastError) : strings.t("notice.waiting") })
    if (s.sleepError !== "")
      out.push({ glyph: "󰀦", text: strings.t("notice.sleepError").arg(s.sleepError) })
    if (s.policyConflict)
      out.push({ glyph: "󰀦", text: strings.t("notice.conflict").arg(s.policyConflict.source) })
    if (root.otherHolders.length > 0 && !s.inhibitHeld)
      out.push({ glyph: "󰋽", text: strings.t("notice.others").arg(root.otherHolders.map(function(h) { return h.who }).join(", ")) })
    if (s.inhibitHeld && root.runningOnBattery)
      out.push({ glyph: "󰋽", text: strings.t("notice.hot") })
    return out
  }

  onOpenedChanged: {
    root.cursorActive = false
    if (!root.opened || !root.ready) return
    root.cursorRow = root.runningOnBattery && root.batteryPresent ? "battery" : "ac"
    root.cursorColumn = root.selectedColumn(root.cursorRow)
    root.service.refresh()
    root.service.probeNativeLock()
  }

  // While the panel is open, keep its numbers fresh whatever the policy.
  Timer {
    interval: 5000
    repeat: true
    running: root.opened && root.ready
    onTriggered: root.service.refresh()
  }

  // ---------- the cursor: one highlight, shared by keyboard and mouse ----------

  property bool cursorActive: false
  property string cursorRow: "ac"
  property int cursorColumn: 0

  readonly property bool floorShown: root.batteryPresent && (root.batteryChoice === "awake" || root.next)
  readonly property var rows: ["ac"]
    .concat(root.batteryPresent ? ["battery"] : [])
    .concat(root.floorShown ? ["floor"] : [])
    .concat(["next", "lock"])

  onRowsChanged: if (root.rows.indexOf(root.cursorRow) === -1) root.cursorRow = "battery"

  function rowValues(row) {
    if (row === "ac" || row === "battery") return Policy.CHOICES
    return row === "floor" ? Policy.FLOORS : []
  }

  function selectedColumn(row) {
    var value = row === "ac" ? root.acChoice : (row === "battery" ? root.batteryChoice : root.batteryFloor)
    return Math.max(0, root.rowValues(row).indexOf(value))
  }

  function moveCursor(dx, dy) {
    // The first key only shows where the cursor is.
    if (!root.cursorActive) { root.cursorActive = true; return }
    if (dy !== 0) {
      var at = Math.max(0, root.rows.indexOf(root.cursorRow))
      var to = Math.max(0, Math.min(root.rows.length - 1, at + dy))
      if (to === at) return
      root.cursorRow = root.rows[to]
      root.cursorColumn = root.selectedColumn(root.cursorRow)
    } else {
      var last = root.rowValues(root.cursorRow).length - 1
      root.cursorColumn = Math.max(0, Math.min(Math.max(0, last), root.cursorColumn + dx))
    }
  }

  function hoverCursor(row, column) {
    root.cursorActive = true
    root.cursorRow = row
    root.cursorColumn = column
  }

  function pick(row, column) {
    if (!root.ready) return
    var value = root.rowValues(row)[column]
    if (row === "ac") root.service.setAcChoice(value)
    else if (row === "battery") root.service.setBatteryChoice(value)
    else if (row === "floor") root.service.setBatteryFloor(value)
    else if (row === "next") root.service.setNext(!root.next)
    else if (row === "lock") root.service.setLockOnLid(!root.lockOnLid)
  }

  // ---------- bar item ----------

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.barGlyph
    active: false
    tooltipText: root.barTooltip()
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) { if (root.ready) root.service.setNext(!root.next) }
      else root.toggle()
    }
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
      onMoveRequested: function(dx, dy) { root.moveCursor(dx, dy) }
      onActivateRequested: {
        if (root.cursorActive) root.pick(root.cursorRow, root.cursorColumn)
        else root.cursorActive = true
      }
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onCloseRequested: root.close()

      Column {
        id: panelColumn
        width: parent.width
        spacing: Style.space(14)

        PanelHero {
          title: root.heroTitle()
          meta: root.heroMeta()
          foreground: root.foreground
          fontFamily: root.fontFamily
          iconComponent: Text {
            textFormat: Text.PlainText
            text: root.staysAwake(root.effective) ? Policy.glyph(true, true) : Policy.glyph(false, false)
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.display
          }
        }

        PanelSeparator { foreground: root.foreground }

        SourceSection {
          row: "ac"
          glyph: "󰚥"
          title: strings.t("source.ac")
          current: root.ready && !root.runningOnBattery
          note: root.caption(true)
        }

        SourceSection {
          visible: root.batteryPresent
          row: "battery"
          glyph: "󰁹"
          title: strings.t("source.battery")
          current: root.runningOnBattery
          note: root.caption(false)

          // Only when something can keep it awake on battery.
          Item {
            visible: root.floorShown
            width: parent.width
            implicitHeight: floorChips.implicitHeight

            Text {
              textFormat: Text.PlainText
              text: strings.t("floor.title")
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              elide: Text.ElideRight
              anchors.left: parent.left
              anchors.right: floorChips.left
              anchors.rightMargin: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
            }

            Row {
              id: floorChips
              anchors.right: parent.right
              spacing: Style.space(4)

              Repeater {
                model: Policy.FLOORS

                Button {
                  required property int modelData
                  required property int index
                  text: modelData > 0 ? root.percent(modelData) : strings.t("floor.never")
                  fontSize: Style.font.caption
                  fontFamily: root.fontFamily
                  foreground: root.foreground
                  horizontalPadding: Style.space(8)
                  verticalPadding: Style.space(3)
                  bordered: true
                  selected: root.batteryFloor === modelData
                  hasCursor: root.cursorActive && root.cursorRow === "floor" && root.cursorColumn === index
                  onHovered: function(h) { if (h) root.hoverCursor("floor", index) }
                  onClicked: root.pick("floor", index)
                }
              }
            }
          }
        }

        PanelSeparator { foreground: root.foreground }

        Column {
          width: parent.width
          spacing: Style.space(4)

          SwitchRow {
            row: "next"
            glyph: "󰅶"
            title: strings.t("next.title")
            subtitle: root.next ? strings.t("next.armed") : strings.t("next.subtitle")
            checked: root.next
          }

          SwitchRow {
            row: "lock"
            glyph: root.lockOnLid ? "󰌾" : "󰌿"
            title: strings.t("lock.title")
            subtitle: root.lockOnLid || !root.ready || !root.service.nativeLidLock
              ? strings.t("lock.on") : strings.t("lock.off")
            checked: root.lockOnLid
          }
        }

        PanelSeparator {
          visible: root.notices.length > 0
          foreground: root.foreground
        }

        Column {
          visible: root.notices.length > 0
          width: parent.width
          spacing: Style.space(8)

          Repeater {
            model: root.notices

            Row {
              id: notice
              required property var modelData
              width: parent.width

              Text {
                id: noticeGlyph
                textFormat: Text.PlainText
                text: notice.modelData.glyph
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.subtitle
                width: root.glyphColumn
              }

              // May carry a program's name or the system's own words.
              Text {
                textFormat: Text.PlainText
                text: notice.modelData.text
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                wrapMode: Text.Wrap
                maximumLineCount: 4
                elide: Text.ElideRight
                width: notice.width - noticeGlyph.width
                anchors.verticalCenter: noticeGlyph.verticalCenter
                anchors.verticalCenterOffset: lineCount > 1 ? (height - noticeGlyph.height) / 2 : 0
              }
            }
          }
        }
      }
    }
  }

  // One power source: its name, the three things a close can do there, and
  // what that comes to right now.
  component SourceSection: Column {
    id: section
    required property string row
    required property string glyph
    required property string title
    required property bool current
    required property string note

    width: parent ? parent.width : 0
    spacing: Style.space(6)

    Item {
      width: parent.width
      implicitHeight: sectionTitle.implicitHeight

      Text {
        id: sectionGlyph
        textFormat: Text.PlainText
        text: section.glyph
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.subtitle
        width: root.glyphColumn
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
      }

      Text {
        id: sectionTitle
        textFormat: Text.PlainText
        text: section.title
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
        font.bold: true
        elide: Text.ElideRight
        anchors.left: sectionGlyph.right
        anchors.right: nowLabel.left
        anchors.rightMargin: Style.space(8)
      }

      // Which of the two applies at this moment.
      Text {
        id: nowLabel
        textFormat: Text.PlainText
        text: strings.t("source.now")
        opacity: section.current ? 1 : 0
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        font.bold: true
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        Behavior on opacity { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }
      }
    }

    Row {
      id: segments
      width: parent.width
      spacing: Style.space(6)

      Repeater {
        model: Policy.CHOICES

        Button {
          required property string modelData
          required property int index
          width: (segments.width - segments.spacing * (Policy.CHOICES.length - 1)) / Policy.CHOICES.length
          text: strings.t("choice." + modelData)
          iconText: modelData === "sleep" ? Policy.glyph(false, false) : (modelData === "awake" ? Policy.glyph(true, true) : "")
          iconSize: Style.font.body
          fontFamily: root.fontFamily
          foreground: root.foreground
          bordered: true
          enabled: root.ready
          selected: (section.row === "ac" ? root.acChoice : root.batteryChoice) === modelData
          hasCursor: root.cursorActive && root.cursorRow === section.row && root.cursorColumn === index
          onHovered: function(h) { if (h) root.hoverCursor(section.row, index) }
          onClicked: root.pick(section.row, index)
        }
      }
    }

    Text {
      textFormat: Text.PlainText
      text: section.note
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
      elide: Text.ElideRight
      width: parent.width
    }
  }

  // A labelled switch. The whole row is the target.
  component SwitchRow: CursorSurface {
    id: switchRow
    required property string row
    required property string glyph
    required property string title
    required property string subtitle
    required property bool checked

    // The highlight reaches past the content, which stays on the panel's edge.
    readonly property real bleed: Style.space(6)
    x: -bleed
    width: parent ? parent.width + bleed * 2 : 0
    foreground: root.foreground
    hasCursor: root.cursorActive && root.cursorRow === row
    implicitHeight: switchLabels.implicitHeight + Style.spacing.xl

    Text {
      id: switchGlyph
      textFormat: Text.PlainText
      text: switchRow.glyph
      color: root.foreground
      font.family: root.fontFamily
      font.pixelSize: Style.font.subtitle
      width: root.glyphColumn
      anchors.left: parent.left
      anchors.leftMargin: switchRow.bleed
      anchors.verticalCenter: parent.verticalCenter
    }

    Column {
      id: switchLabels
      anchors.left: switchGlyph.right
      anchors.right: rowSwitch.left
      anchors.rightMargin: Style.space(10)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(1)

      Text {
        textFormat: Text.PlainText
        text: switchRow.title
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
        elide: Text.ElideRight
        width: parent.width
      }

      Text {
        textFormat: Text.PlainText
        text: switchRow.subtitle
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        elide: Text.ElideRight
        width: parent.width
      }
    }

    ToggleSwitch {
      id: rowSwitch
      anchors.right: parent.right
      anchors.rightMargin: switchRow.bleed
      anchors.verticalCenter: parent.verticalCenter
      checked: switchRow.checked
      interactive: false
      foreground: root.foreground
    }

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      enabled: root.ready
      cursorShape: Qt.PointingHandCursor
      onEntered: root.hoverCursor(switchRow.row, 0)
      onClicked: root.pick(switchRow.row, 0)
    }
  }
}
