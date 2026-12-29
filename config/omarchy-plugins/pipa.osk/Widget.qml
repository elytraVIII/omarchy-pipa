import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import Quickshell.Io
import qs.Ui
import qs.Commons as Commons

BarWidget {
  id: root
  moduleName: "pipa.osk"

  property bool keyboardOpen: false
  property bool fabTucked: false
  property bool shiftActive: false
  property bool capsActive: false
  property bool ctrlActive: false
  property bool altActive: false
  property bool superActive: false

  readonly property bool upper: shiftActive !== capsActive
  readonly property int keyRadius: Math.max(6, Commons.Style.cornerRadius > 0 ? Commons.Style.cornerRadius : 8)
  readonly property color bgColor: Commons.Color.popups.background
  readonly property color borderColor: Commons.Color.popups.border
  readonly property color fgColor: Commons.Color.popups.text
  readonly property color accentColor: Commons.Color.accent
  readonly property color urgentColor: Commons.Color.urgent
  readonly property color keyBg: Qt.rgba(fgColor.r, fgColor.g, fgColor.b, 0.10)
  readonly property color keyBgPressed: Qt.rgba(accentColor.r, accentColor.g, accentColor.b, 0.35)
  readonly property color modBg: Qt.rgba(fgColor.r, fgColor.g, fgColor.b, 0.18)
  readonly property color keyBorder: Qt.rgba(fgColor.r, fgColor.g, fgColor.b, 0.16)
  readonly property string uiFont: Commons.Style.fontFamily || "monospace"

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  function toggleKeyboard() {
    root.keyboardOpen = !root.keyboardOpen
    if (!root.keyboardOpen) {
      root.shiftActive = false
      root.ctrlActive = false
      root.altActive = false
      root.superActive = false
      root.fabTucked = false
      fabIdleTimer.restart()
    }
  }

  function closeKeyboard() {
    root.keyboardOpen = false
    root.shiftActive = false
    root.ctrlActive = false
    root.altActive = false
    root.superActive = false
    root.fabTucked = false
    fabIdleTimer.restart()
  }

  function sendKey(def) {
    if (def.type === "close") {
      root.closeKeyboard()
      return
    }
    if (def.type === "mod") {
      if (def.mod === "shift") root.shiftActive = !root.shiftActive
      else if (def.mod === "caps") root.capsActive = !root.capsActive
      else if (def.mod === "ctrl") root.ctrlActive = !root.ctrlActive
      else if (def.mod === "alt") root.altActive = !root.altActive
      else if (def.mod === "super") root.superActive = !root.superActive
      return
    }

    var args = ["wtype"]
    var useMod = root.ctrlActive || root.altActive || root.superActive
    var holdShift = root.shiftActive && (useMod || def.type === "key")

    if (root.ctrlActive) args.push("-M", "ctrl")
    if (root.altActive) args.push("-M", "alt")
    if (root.superActive) args.push("-M", "logo")
    if (holdShift) args.push("-M", "shift")
    if (useMod || holdShift) args.push("-s", "25")

    if (def.type === "key") {
      args.push("-k", def.key)
    } else if (def.type === "char") {
      if (useMod) {
        // Use valid XKB keysym name for shortcuts like Ctrl+minus, Ctrl+slash, Ctrl+c
        args.push("-k", def.keysym || def.lower)
      } else {
        var out = def.sym
          ? (root.shiftActive ? def.upper : def.lower)
          : (root.upper ? def.upper : def.lower)
        args.push("--", out)
      }
    }

    if (useMod || holdShift) args.push("-s", "25")
    if (holdShift) args.push("-m", "shift")
    if (root.superActive) args.push("-m", "logo")
    if (root.altActive) args.push("-m", "alt")
    if (root.ctrlActive) args.push("-m", "ctrl")

    Quickshell.execDetached(args)

    // Auto-release one-shot sticky modifiers
    root.shiftActive = false
    root.ctrlActive = false
    root.altActive = false
    root.superActive = false
  }

  function keyLabel(def) {
    if (def.type === "char") {
      if (def.sym) return root.shiftActive ? def.upper : def.lower
      return root.upper ? def.upper : def.lower
    }
    return def.label || ""
  }

  function isModActive(def) {
    if (def.type !== "mod") return false
    if (def.mod === "shift") return root.shiftActive
    if (def.mod === "caps") return root.capsActive
    if (def.mod === "ctrl") return root.ctrlActive
    if (def.mod === "alt") return root.altActive
    if (def.mod === "super") return root.superActive
    return false
  }

  readonly property var rows: [
    // Row 0: Esc, F1-F12, Del, Close
    [
      { label: "Esc", type: "key", key: "Escape", w: 1.0, modStyle: true },
      { label: "F1",  type: "key", key: "F1",  w: 0.9, modStyle: true },
      { label: "F2",  type: "key", key: "F2",  w: 0.9, modStyle: true },
      { label: "F3",  type: "key", key: "F3",  w: 0.9, modStyle: true },
      { label: "F4",  type: "key", key: "F4",  w: 0.9, modStyle: true },
      { label: "F5",  type: "key", key: "F5",  w: 0.9, modStyle: true },
      { label: "F6",  type: "key", key: "F6",  w: 0.9, modStyle: true },
      { label: "F7",  type: "key", key: "F7",  w: 0.9, modStyle: true },
      { label: "F8",  type: "key", key: "F8",  w: 0.9, modStyle: true },
      { label: "F9",  type: "key", key: "F9",  w: 0.9, modStyle: true },
      { label: "F10", type: "key", key: "F10", w: 0.9, modStyle: true },
      { label: "F11", type: "key", key: "F11", w: 0.9, modStyle: true },
      { label: "F12", type: "key", key: "F12", w: 0.9, modStyle: true },
      { label: "Del", type: "key", key: "Delete", w: 1.0, modStyle: true },
      { label: "✕",   type: "close", w: 1.0, closeStyle: true }
    ],
    // Row 1: Numbers
    [
      { lower: "`", upper: "~", keysym: "grave", type: "char", sym: true, w: 1.0 },
      { lower: "1", upper: "!", keysym: "1", type: "char", sym: true, w: 1.0 },
      { lower: "2", upper: "@", keysym: "2", type: "char", sym: true, w: 1.0 },
      { lower: "3", upper: "#", keysym: "3", type: "char", sym: true, w: 1.0 },
      { lower: "4", upper: "$", keysym: "4", type: "char", sym: true, w: 1.0 },
      { lower: "5", upper: "%", keysym: "5", type: "char", sym: true, w: 1.0 },
      { lower: "6", upper: "^", keysym: "6", type: "char", sym: true, w: 1.0 },
      { lower: "7", upper: "&", keysym: "7", type: "char", sym: true, w: 1.0 },
      { lower: "8", upper: "*", keysym: "8", type: "char", sym: true, w: 1.0 },
      { lower: "9", upper: "(", keysym: "9", type: "char", sym: true, w: 1.0 },
      { lower: "0", upper: ")", keysym: "0", type: "char", sym: true, w: 1.0 },
      { lower: "-", upper: "_", keysym: "minus", type: "char", sym: true, w: 1.0 },
      { lower: "=", upper: "+", keysym: "equal", type: "char", sym: true, w: 1.0 },
      { label: "⌫", type: "key", key: "BackSpace", w: 1.8, modStyle: true }
    ],
    // Row 2: QWERTY
    [
      { label: "Tab", type: "key", key: "Tab", w: 1.4, modStyle: true },
      { lower: "q", upper: "Q", type: "char", w: 1.0 },
      { lower: "w", upper: "W", type: "char", w: 1.0 },
      { lower: "e", upper: "E", type: "char", w: 1.0 },
      { lower: "r", upper: "R", type: "char", w: 1.0 },
      { lower: "t", upper: "T", type: "char", w: 1.0 },
      { lower: "y", upper: "Y", type: "char", w: 1.0 },
      { lower: "u", upper: "U", type: "char", w: 1.0 },
      { lower: "i", upper: "I", type: "char", w: 1.0 },
      { lower: "o", upper: "O", type: "char", w: 1.0 },
      { lower: "p", upper: "P", type: "char", w: 1.0 },
      { lower: "[", upper: "{", keysym: "bracketleft", type: "char", sym: true, w: 1.0 },
      { lower: "]", upper: "}", keysym: "bracketright", type: "char", sym: true, w: 1.0 },
      { lower: "\\", upper: "|", keysym: "backslash", type: "char", sym: true, w: 1.4 }
    ],
    // Row 3: Home row
    [
      { label: "Caps", type: "mod", mod: "caps", w: 1.7, modStyle: true },
      { lower: "a", upper: "A", type: "char", w: 1.0 },
      { lower: "s", upper: "S", type: "char", w: 1.0 },
      { lower: "d", upper: "D", type: "char", w: 1.0 },
      { lower: "f", upper: "F", type: "char", w: 1.0 },
      { lower: "g", upper: "G", type: "char", w: 1.0 },
      { lower: "h", upper: "H", type: "char", w: 1.0 },
      { lower: "j", upper: "J", type: "char", w: 1.0 },
      { lower: "k", upper: "K", type: "char", w: 1.0 },
      { lower: "l", upper: "L", type: "char", w: 1.0 },
      { lower: ";", upper: ":", keysym: "semicolon", type: "char", sym: true, w: 1.0 },
      { lower: "'", upper: "\"", keysym: "apostrophe", type: "char", sym: true, w: 1.0 },
      { label: "Enter", type: "key", key: "Return", w: 2.1, modStyle: true }
    ],
    // Row 4: Shift row
    [
      { label: "⇧ Shift", type: "mod", mod: "shift", w: 2.2, modStyle: true },
      { lower: "z", upper: "Z", type: "char", w: 1.0 },
      { lower: "x", upper: "X", type: "char", w: 1.0 },
      { lower: "c", upper: "C", type: "char", w: 1.0 },
      { lower: "v", upper: "V", type: "char", w: 1.0 },
      { lower: "b", upper: "B", type: "char", w: 1.0 },
      { lower: "n", upper: "N", type: "char", w: 1.0 },
      { lower: "m", upper: "M", type: "char", w: 1.0 },
      { lower: ",", upper: "<", keysym: "comma", type: "char", sym: true, w: 1.0 },
      { lower: ".", upper: ">", keysym: "period", type: "char", sym: true, w: 1.0 },
      { lower: "/", upper: "?", keysym: "slash", type: "char", sym: true, w: 1.0 },
      { label: "⇧", type: "mod", mod: "shift", w: 1.6, modStyle: true }
    ],
    // Row 5: Modifiers, space, arrows, close
    [
      { label: "Ctrl",  type: "mod", mod: "ctrl",  w: 1.3, modStyle: true },
      { label: "Super", type: "mod", mod: "super", w: 1.3, modStyle: true },
      { label: "Alt",   type: "mod", mod: "alt",   w: 1.2, modStyle: true },
      { label: "Space", type: "key", key: "space", w: 5.5 },
      { label: "←",     type: "key", key: "Left",  w: 1.0, modStyle: true },
      { label: "↓",     type: "key", key: "Down",  w: 1.0, modStyle: true },
      { label: "↑",     type: "key", key: "Up",    w: 1.0, modStyle: true },
      { label: "→",     type: "key", key: "Right", w: 1.0, modStyle: true },
      { label: "Hide",  type: "close", w: 1.5, closeStyle: true }
    ]
  ]

  // Top-bar toggle icon
  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󰌌"
    active: root.keyboardOpen
    tooltipText: root.keyboardOpen ? "Hide On-Screen Keyboard" : "Show On-Screen Keyboard"
    onPressed: function() {
      root.toggleKeyboard()
    }
  }

  // Auto-tuck the floating circle into the right edge after 4 seconds idle
  Timer {
    id: fabIdleTimer
    interval: 4000
    running: !root.keyboardOpen && !root.fabTucked
    repeat: false
    onTriggered: root.fabTucked = true
  }

  // Small floating circle on the right edge (auto-tucks when idle, hides while keyboard is open)
  PanelWindow {
    id: fabWindow
    visible: !root.keyboardOpen
    color: "transparent"

    anchors {
      right: true
    }
    margins {
      right: 0
    }

    implicitWidth: 60
    implicitHeight: 50

    WlrLayershell.namespace: "omarchy-osk-fab"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
    exclusionMode: ExclusionMode.Ignore

    Rectangle {
      id: fab
      width: 46
      height: 46
      anchors.verticalCenter: parent.verticalCenter
      x: root.fabTucked ? 32 : 2
      radius: width / 2
      opacity: root.fabTucked ? 0.30 : 0.92
      color: fabMouse.pressed ? root.accentColor : root.bgColor
      border.width: 1.5
      border.color: root.accentColor

      Behavior on x { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
      Behavior on opacity { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
      Behavior on color { ColorAnimation { duration: 120 } }

      Text {
        anchors.centerIn: parent
        text: "󰌌"
        font.family: root.uiFont
        font.pixelSize: 20
        color: fabMouse.pressed ? root.bgColor : root.fgColor
      }

      MouseArea {
        id: fabMouse
        anchors.fill: parent
        cursorShape: Qt.PointingHandCursor
        hoverEnabled: true
        onEntered: {
          root.fabTucked = false
          fabIdleTimer.restart()
        }
        onClicked: root.keyboardOpen = true
      }
    }
  }

  // Full theme-aware on-screen keyboard overlay docked to the bottom
  PanelWindow {
    id: oskWindow
    visible: root.keyboardOpen
    color: "transparent"

    anchors {
      bottom: true
      left: true
      right: true
    }

    implicitHeight: 336

    WlrLayershell.namespace: "omarchy-osk"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
    exclusionMode: ExclusionMode.Auto

    Rectangle {
      id: panel
      anchors.fill: parent
      anchors.leftMargin: 10
      anchors.rightMargin: 10
      anchors.bottomMargin: 10
      radius: Math.max(10, root.keyRadius + 4)
      color: Qt.rgba(root.bgColor.r, root.bgColor.g, root.bgColor.b, 0.96)
      border.width: 1.5
      border.color: Qt.rgba(root.borderColor.r, root.borderColor.g, root.borderColor.b, 0.75)

      ColumnLayout {
        anchors.fill: parent
        anchors.margins: 10
        spacing: 7

        Repeater {
          model: root.rows

          RowLayout {
            id: keyRow
            required property var modelData
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 6

            Repeater {
              model: keyRow.modelData

              Rectangle {
                id: keyRect
                required property var modelData
                readonly property bool isModOn: root.isModActive(modelData)
                readonly property bool isClose: modelData.closeStyle === true
                readonly property bool isMod: modelData.modStyle === true

                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.preferredWidth: Math.round((modelData.w || 1.0) * 100)
                radius: root.keyRadius

                color: keyMouse.pressed
                  ? root.keyBgPressed
                  : (isModOn
                      ? root.accentColor
                      : (isClose
                          ? Qt.rgba(root.urgentColor.r, root.urgentColor.g, root.urgentColor.b, 0.25)
                          : (isMod ? root.modBg : root.keyBg)))

                border.width: 1
                border.color: isModOn
                  ? root.accentColor
                  : (isClose
                      ? Qt.rgba(root.urgentColor.r, root.urgentColor.g, root.urgentColor.b, 0.65)
                      : root.keyBorder)

                Text {
                  anchors.centerIn: parent
                  text: root.keyLabel(keyRect.modelData)
                  font.family: root.uiFont
                  font.pixelSize: keyRect.modelData.type === "char" ? 17 : 13
                  font.bold: keyRect.isModOn || keyRect.isClose
                  color: keyRect.isModOn
                    ? root.bgColor
                    : (keyRect.isClose ? root.urgentColor : root.fgColor)
                }

                MouseArea {
                  id: keyMouse
                  anchors.fill: parent
                  onPressed: root.sendKey(keyRect.modelData)
                }
              }
            }
          }
        }
      }
    }
  }
}
