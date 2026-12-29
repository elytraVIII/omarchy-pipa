import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Io
import qs.Ui
import qs.Commons as Commons

BarWidget {
  id: root
  moduleName: "pipa.osk"

  property bool keyboardOpen: false
  property bool fabTucked: false
  property bool raiseRemapping: false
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
  readonly property string ydotoolSocket: (Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/.ydotool_socket"
  readonly property string insetFilePath: (Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/omarchy-osk-height"
  readonly property int keyboardHeight: 336

  function writeInset(px) {
    Quickshell.execDetached(["sh", "-c", "printf '%s\\n' \"$1\" > \"$2\"", "sh", String(px), root.insetFilePath])
  }

  onKeyboardOpenChanged: root.writeInset(root.keyboardOpen ? root.keyboardHeight : 0)
  Component.onCompleted: root.writeInset(root.keyboardOpen ? root.keyboardHeight : 0)
  Component.onDestruction: root.writeInset(0)

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  function toggleKeyboard() {
    if (root.keyboardOpen) {
      root.closeKeyboard()
    } else {
      root.keyboardOpen = true
    }
  }

  function clearModifiers() {
    root.shiftActive = false
    root.ctrlActive = false
    root.altActive = false
    root.superActive = false
  }

  function closeKeyboard() {
    root.keyboardOpen = false
    root.clearModifiers()
    root.fabTucked = false
    fabIdleTimer.restart()
  }

  IpcHandler {
    target: "osk"
    function show(): void { root.keyboardOpen = true }
    function hide(): void { root.closeKeyboard() }
    function toggle(): void { root.toggleKeyboard() }
    function setModifier(name: string, active: bool): void {
      if (name === "shift") root.shiftActive = active
      else if (name === "caps") root.capsActive = active
      else if (name === "ctrl") root.ctrlActive = active
      else if (name === "alt") root.altActive = active
      else if (name === "super") root.superActive = active
    }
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

    // Send real Linux evdev keycodes via ydotool (/dev/uinput) so Hyprland
    // shortcuts like Super+K, Super+Return, Ctrl+C, Alt+Tab work identically
    // to a physical USB keyboard (wtype's synthetic keymap maps keys to Escape).
    var seq = []
    var holdShift = (def.type === "char" && !def.sym && !(root.ctrlActive || root.altActive || root.superActive))
      ? root.upper
      : root.shiftActive

    if (root.ctrlActive) seq.push("29:1")
    if (root.altActive) seq.push("56:1")
    if (root.superActive) seq.push("125:1")
    if (holdShift) seq.push("42:1")

    if (def.code !== undefined) {
      seq.push(def.code + ":1", def.code + ":0")
    }

    if (holdShift) seq.push("42:0")
    if (root.superActive) seq.push("125:0")
    if (root.altActive) seq.push("56:0")
    if (root.ctrlActive) seq.push("29:0")

    if (seq.length > 0) {
      Quickshell.execDetached(["env", "YDOTOOL_SOCKET=" + root.ydotoolSocket, "ydotool", "key"].concat(seq))
    }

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
      { label: "Esc", type: "key", code: 1,   w: 1.0, modStyle: true },
      { label: "F1",  type: "key", code: 59,  w: 0.9, modStyle: true },
      { label: "F2",  type: "key", code: 60,  w: 0.9, modStyle: true },
      { label: "F3",  type: "key", code: 61,  w: 0.9, modStyle: true },
      { label: "F4",  type: "key", code: 62,  w: 0.9, modStyle: true },
      { label: "F5",  type: "key", code: 63,  w: 0.9, modStyle: true },
      { label: "F6",  type: "key", code: 64,  w: 0.9, modStyle: true },
      { label: "F7",  type: "key", code: 65,  w: 0.9, modStyle: true },
      { label: "F8",  type: "key", code: 66,  w: 0.9, modStyle: true },
      { label: "F9",  type: "key", code: 67,  w: 0.9, modStyle: true },
      { label: "F10", type: "key", code: 68,  w: 0.9, modStyle: true },
      { label: "F11", type: "key", code: 87,  w: 0.9, modStyle: true },
      { label: "F12", type: "key", code: 88,  w: 0.9, modStyle: true },
      { label: "Del", type: "key", code: 111, w: 1.0, modStyle: true },
      { label: "✕",   type: "close", w: 1.0, closeStyle: true }
    ],
    // Row 1: Numbers
    [
      { lower: "`", upper: "~", code: 41, type: "char", sym: true, w: 1.0 },
      { lower: "1", upper: "!", code: 2,  type: "char", sym: true, w: 1.0 },
      { lower: "2", upper: "@", code: 3,  type: "char", sym: true, w: 1.0 },
      { lower: "3", upper: "#", code: 4,  type: "char", sym: true, w: 1.0 },
      { lower: "4", upper: "$", code: 5,  type: "char", sym: true, w: 1.0 },
      { lower: "5", upper: "%", code: 6,  type: "char", sym: true, w: 1.0 },
      { lower: "6", upper: "^", code: 7,  type: "char", sym: true, w: 1.0 },
      { lower: "7", upper: "&", code: 8,  type: "char", sym: true, w: 1.0 },
      { lower: "8", upper: "*", code: 9,  type: "char", sym: true, w: 1.0 },
      { lower: "9", upper: "(", code: 10, type: "char", sym: true, w: 1.0 },
      { lower: "0", upper: ")", code: 11, type: "char", sym: true, w: 1.0 },
      { lower: "-", upper: "_", code: 12, type: "char", sym: true, w: 1.0 },
      { lower: "=", upper: "+", code: 13, type: "char", sym: true, w: 1.0 },
      { label: "⌫", type: "key", code: 14, w: 1.8, modStyle: true }
    ],
    // Row 2: QWERTY
    [
      { label: "Tab", type: "key", code: 15, w: 1.4, modStyle: true },
      { lower: "q", upper: "Q", code: 16, type: "char", w: 1.0 },
      { lower: "w", upper: "W", code: 17, type: "char", w: 1.0 },
      { lower: "e", upper: "E", code: 18, type: "char", w: 1.0 },
      { lower: "r", upper: "R", code: 19, type: "char", w: 1.0 },
      { lower: "t", upper: "T", code: 20, type: "char", w: 1.0 },
      { lower: "y", upper: "Y", code: 21, type: "char", w: 1.0 },
      { lower: "u", upper: "U", code: 22, type: "char", w: 1.0 },
      { lower: "i", upper: "I", code: 23, type: "char", w: 1.0 },
      { lower: "o", upper: "O", code: 24, type: "char", w: 1.0 },
      { lower: "p", upper: "P", code: 25, type: "char", w: 1.0 },
      { lower: "[", upper: "{", code: 26, type: "char", sym: true, w: 1.0 },
      { lower: "]", upper: "}", code: 27, type: "char", sym: true, w: 1.0 },
      { lower: "\\", upper: "|", code: 43, type: "char", sym: true, w: 1.4 }
    ],
    // Row 3: Home row
    [
      { label: "Caps", type: "mod", mod: "caps", w: 1.7, modStyle: true },
      { lower: "a", upper: "A", code: 30, type: "char", w: 1.0 },
      { lower: "s", upper: "S", code: 31, type: "char", w: 1.0 },
      { lower: "d", upper: "D", code: 32, type: "char", w: 1.0 },
      { lower: "f", upper: "F", code: 33, type: "char", w: 1.0 },
      { lower: "g", upper: "G", code: 34, type: "char", w: 1.0 },
      { lower: "h", upper: "H", code: 35, type: "char", w: 1.0 },
      { lower: "j", upper: "J", code: 36, type: "char", w: 1.0 },
      { lower: "k", upper: "K", code: 37, type: "char", w: 1.0 },
      { lower: "l", upper: "L", code: 38, type: "char", w: 1.0 },
      { lower: ";", upper: ":", code: 39, type: "char", sym: true, w: 1.0 },
      { lower: "'", upper: "\"", code: 40, type: "char", sym: true, w: 1.0 },
      { label: "Enter", type: "key", code: 28, w: 2.1, modStyle: true }
    ],
    // Row 4: Shift row
    [
      { label: "⇧ Shift", type: "mod", mod: "shift", w: 2.2, modStyle: true },
      { lower: "z", upper: "Z", code: 44, type: "char", w: 1.0 },
      { lower: "x", upper: "X", code: 45, type: "char", w: 1.0 },
      { lower: "c", upper: "C", code: 46, type: "char", w: 1.0 },
      { lower: "v", upper: "V", code: 47, type: "char", w: 1.0 },
      { lower: "b", upper: "B", code: 48, type: "char", w: 1.0 },
      { lower: "n", upper: "N", code: 49, type: "char", w: 1.0 },
      { lower: "m", upper: "M", code: 50, type: "char", w: 1.0 },
      { lower: ",", upper: "<", code: 51, type: "char", sym: true, w: 1.0 },
      { lower: ".", upper: ">", code: 52, type: "char", sym: true, w: 1.0 },
      { lower: "/", upper: "?", code: 53, type: "char", sym: true, w: 1.0 },
      { label: "⇧", type: "mod", mod: "shift", w: 1.6, modStyle: true }
    ],
    // Row 5: Modifiers, space, arrows
    [
      { label: "Ctrl",  type: "mod", mod: "ctrl",  w: 1.3, modStyle: true },
      { label: "Super", type: "mod", mod: "super", w: 1.3, modStyle: true },
      { label: "Alt",   type: "mod", mod: "alt",   w: 1.2, modStyle: true },
      { label: "Space", type: "key", code: 57, w: 7.0 },
      { label: "←",     type: "key", code: 105, w: 1.0, modStyle: true },
      { label: "↓",     type: "key", code: 108, w: 1.0, modStyle: true },
      { label: "↑",     type: "key", code: 103, w: 1.0, modStyle: true },
      { label: "→",     type: "key", code: 106, w: 1.0, modStyle: true }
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

  // Auto-raise omarchy-osk above newly opened overlays (omarchy-menu, OSD,
  // notifications, clipboard, etc.) since Hyprland stacks same-level Overlay
  // surfaces by map order.
  Timer {
    id: raiseTimer
    interval: 20
    repeat: false
    onTriggered: root.raiseRemapping = false
  }

  Connections {
    target: Hyprland
    function onRawEvent(event) {
      if (!event || String(event.name) !== "openlayer" || root.raiseRemapping) return
      var ns = String(event.data || "")
      if (ns === "" ||
          ns.indexOf("omarchy-osk") === 0 ||
          ns.indexOf("omarchy-lock") === 0 ||
          ns === "omarchy-polkit" ||
          ns === "omarchy-shutdown" ||
          ns === "omarchy-restart-cover" ||
          ns === "org.omarchy.screensaver" ||
          ns === "omarchy-background" ||
          ns === "owe-background" ||
          ns.indexOf("omarchy-bar") === 0 ||
          ns.indexOf("omarchy-dock") === 0) {
        return
      }
      root.raiseRemapping = true
      raiseTimer.restart()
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
    visible: !root.keyboardOpen && !root.raiseRemapping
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
    visible: root.keyboardOpen && !root.raiseRemapping
    color: "transparent"

    anchors {
      bottom: true
      left: true
      right: true
    }

    implicitHeight: root.keyboardHeight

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
