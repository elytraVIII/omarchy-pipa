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
  property bool fabPlaced: false
  property bool fabDragging: false
  property real fabX: 0
  property real fabY: 0
  property var repeatKeyDef: null
  property var keyQueue: []
  property var savedFloating: ({})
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
  readonly property string runtimeDir: Quickshell.env("XDG_RUNTIME_DIR") || ""
  readonly property string stateDir: Quickshell.env("XDG_STATE_HOME") || ((Quickshell.env("HOME") || "") + "/.local/state")
  readonly property string fabPosPath: stateDir ? stateDir + "/omarchy/osk-fab-pos" : ""
  readonly property string insetFilePath: runtimeDir ? runtimeDir + "/omarchy-osk-height" : ""
  readonly property int keyboardHeight: 336
  readonly property string activeOutput: (oskWindow.screen && oskWindow.screen.name) ? String(oskWindow.screen.name) : ""

  function saveFabPosition() {
    if (!root.fabPosPath || fabCanvas.width <= 0 || fabCanvas.height <= 0) return
    var maxX = Math.max(1, fabCanvas.width - fab.width)
    var maxY = Math.max(1, fabCanvas.height - fab.height)
    var rx = Math.max(0, Math.min(1, root.fabX / maxX)).toFixed(4)
    var ry = Math.max(0, Math.min(1, root.fabY / maxY)).toFixed(4)
    Quickshell.execDetached([
      "sh", "-c",
      "mkdir -p -- \"$(dirname -- \"$2\")\" && printf '%s\\n' \"$1\" > \"$2\"",
      "sh", rx + " " + ry, root.fabPosPath
    ])
  }

  function loadFabPosition(raw) {
    var parts = String(raw || "").trim().split(/\s+/)
    if (parts.length !== 2) return
    var rx = parseFloat(parts[0])
    var ry = parseFloat(parts[1])
    if (isNaN(rx) || isNaN(ry) || rx < 0 || rx > 1 || ry < 0 || ry > 1) return
    root.fabRxPending = rx
    root.fabRyPending = ry
    root.fabPendingLoad = true
    root.applyPendingFabPosition()
  }

  property bool fabPendingLoad: false
  property real fabRxPending: 0
  property real fabRyPending: 0

  function applyPendingFabPosition() {
    if (!root.fabPendingLoad || fabCanvas.width <= 0 || fabCanvas.height <= 0) return
    root.fabX = root.fabRxPending * Math.max(0, fabCanvas.width - fab.width)
    root.fabY = root.fabRyPending * Math.max(0, fabCanvas.height - fab.height)
    root.fabPlaced = true
    root.fabPendingLoad = false
  }

  FileView {
    path: root.fabPosPath
    printErrors: false
    onLoaded: root.loadFabPosition(text())
  }

  function writeInset(value) {
    if (!root.insetFilePath) return
    Quickshell.execDetached(["sh", "-c", "printf '%s\\n' \"$1\" > \"$2\"", "sh", String(value), root.insetFilePath])
  }

  function publishInset() {
    if (!root.keyboardOpen) {
      root.writeInset("0")
      return
    }
    var payload = root.activeOutput
      ? root.keyboardHeight + " " + root.activeOutput
      : String(root.keyboardHeight)
    root.writeInset(payload)
  }

  onKeyboardOpenChanged: {
    root.publishInset()
    if (root.keyboardOpen) {
      floatingFitTimer.restart()
    } else {
      floatingFitTimer.stop()
      root.stopKeyRepeat()
      root.restoreFloatingWindows()
    }
  }
  onActiveOutputChanged: if (root.keyboardOpen) root.publishInset()
  Component.onCompleted: root.publishInset()
  Component.onDestruction: {
    root.stopKeyRepeat()
    root.restoreFloatingWindows()
    root.writeInset("0")
  }

  // Hold-to-repeat for Backspace, Delete, Space, and arrow keys
  Timer {
    id: keyRepeatDelayTimer
    interval: 360
    repeat: false
    onTriggered: {
      if (root.repeatKeyDef && root.keyboardOpen) {
        root.sendKey(root.repeatKeyDef)
        keyRepeatTimer.start()
      }
    }
  }

  Timer {
    id: keyRepeatTimer
    interval: 55
    repeat: false
    onTriggered: {
      if (root.repeatKeyDef && root.keyboardOpen) {
        root.sendKey(root.repeatKeyDef)
        keyRepeatTimer.restart()
      }
    }
  }

  function startKeyRepeat(def) {
    root.stopKeyRepeat()
    if (!def || !def.repeat) return
    root.repeatKeyDef = def
    keyRepeatDelayTimer.start()
  }

  function stopKeyRepeat() {
    keyRepeatDelayTimer.stop()
    keyRepeatTimer.stop()
    root.repeatKeyDef = null
  }

  // Serialize ydotool calls so rapid consecutive taps (e.g. Backspace) never
  // drop or reorder under process-spawn races.
  Process {
    id: keyProc
    onExited: root.drainKeyQueue()
  }

  function enqueueKeySeq(seq) {
    if (!seq || seq.length === 0) return
    root.keyQueue.push(seq)
    root.drainKeyQueue()
  }

  function drainKeyQueue() {
    if (keyProc.running || root.keyQueue.length === 0) return
    var next = root.keyQueue.shift()
    keyProc.command = ["env", "YDOTOOL_SOCKET=" + root.ydotoolSocket, "ydotool", "key", "-d", "2"].concat(next)
    keyProc.running = true
  }

  // Move/resize floating windows (such as the Omarchy update terminal) above
  // the keyboard when it opens, since Hyprland only applies exclusive zones to
  // tiled windows. Restore them to their original geometry when hidden.
  Timer {
    id: floatingFitTimer
    interval: 60
    repeat: false
    onTriggered: {
      if (root.keyboardOpen && !floatingSnapshotProc.running) {
        floatingSnapshotProc.running = true
      }
    }
  }

  Process {
    id: floatingSnapshotProc
    command: ["sh", "-c", "printf '%s\\n__OMARCHY_OSK_SEP__\\n%s\\n__OMARCHY_OSK_SEP__\\n%s\\n__OMARCHY_OSK_SEP__\\n%s\\n__OMARCHY_OSK_SEP__\\n%s\\n' \"$(hyprctl -j monitors)\" \"$(hyprctl -j clients)\" \"$(hyprctl -j getoption plugin:hyprbars:bar_height 2>/dev/null || echo '{}')\" \"$(hyprctl -j getoption general:border_size 2>/dev/null || echo '{}')\" \"$(hyprctl -j cursorpos 2>/dev/null || echo '{}')\""]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyFloatingFit(text)
    }
  }

  function applyFloatingFit(raw) {
    if (!root.keyboardOpen) return
    var parts = String(raw || "").split("\n__OMARCHY_OSK_SEP__\n")
    if (parts.length < 2) return
    var monitors, clients
    try {
      monitors = JSON.parse(parts[0])
      clients = JSON.parse(parts[1])
    } catch (e) {
      return
    }
    if (!Array.isArray(monitors) || !Array.isArray(clients)) return

    var titlebarHeight = 30
    var borderSize = 2
    if (parts.length >= 3) {
      try {
        var barOpt = JSON.parse(parts[2])
        if (barOpt && typeof barOpt.int === "number" && barOpt.int >= 0) titlebarHeight = barOpt.int
      } catch (e) {}
    }
    if (parts.length >= 4) {
      try {
        var borderOpt = JSON.parse(parts[3])
        if (borderOpt && typeof borderOpt.int === "number" && borderOpt.int >= 0) borderSize = borderOpt.int
      } catch (e) {}
    }

    var mon = null
    for (var i = 0; i < monitors.length; i++) {
      if (root.activeOutput && monitors[i].name === root.activeOutput) {
        mon = monitors[i]
        break
      }
      if (!mon && monitors[i].focused) mon = monitors[i]
    }
    if (!mon && monitors.length > 0) mon = monitors[0]
    if (!mon) return

    var rotated = (mon.transform % 2) === 1
    var scale = mon.scale || 1
    var logW = Math.round((rotated ? mon.height : mon.width) / scale)
    var logH = Math.round((rotated ? mon.width : mon.height) / scale)
    var res = Array.isArray(mon.reserved) ? mon.reserved : [0, 0, 0, 0]
    var leftPad = res[0] || 0
    var topPad = res[1] || 0
    var rightPad = res[2] || 0
    var bottomPad = res[3] || 0
    var safeLeft = (mon.x || 0) + leftPad + 8
    var safeRight = (mon.x || 0) + logW - rightPad - 8
    var safeTop = (mon.y || 0) + topPad + 8
    var safeBottom = (mon.y || 0) + logH - Math.max(bottomPad, root.keyboardHeight) - 8
    var wsId = mon.activeWorkspace ? mon.activeWorkspace.id : -1

    var nextSaved = ({})
    var prevKeys = Object.keys(root.savedFloating)
    for (var k = 0; k < prevKeys.length; k++) {
      nextSaved[prevKeys[k]] = root.savedFloating[prevKeys[k]]
    }

    var cmds = []

    // omarchy-hyprland-titlebars checks pointer coords (getMouseCoordsInternal)
    // in inputIsValid() even for touch events. If the pointer is parked inside
    // the OSK strip on this monitor, nudge it above the keyboard so window
    // titlebar buttons (minimize/maximize/tile/close) stay responsive.
    if (parts.length >= 5) {
      try {
        var cur = JSON.parse(parts[4])
        var monX = mon.x || 0
        var monY = mon.y || 0
        var oskTop = monY + logH - root.keyboardHeight
        if (cur && typeof cur.x === "number" && typeof cur.y === "number"
            && cur.x >= monX && cur.x < monX + logW
            && cur.y >= oskTop && cur.y < monY + logH) {
          var safeCursorY = Math.max(monY + topPad + 40, oskTop - 40)
          cmds.push("dispatch hl.dsp.cursor.move({ x = " + Math.round(cur.x) + ", y = " + Math.round(safeCursorY) + " })")
        }
      } catch (e) {}
    }

    for (var j = 0; j < clients.length; j++) {
      var c = clients[j]
      if (!c || !c.address || !c.floating || c.fullscreen || c.mapped === false || c.hidden === true) continue
      if (!c.workspace || c.workspace.id !== wsId) continue
      if (!c.at || !c.size || c.size[1] <= 0) continue
      var cx = Math.round(c.at[0])
      var cy = Math.round(c.at[1])
      var cw = Math.round(c.size[0])
      var ch = Math.round(c.size[1])
      var hasTitlebar = false
      if (Array.isArray(c.tags)) {
        for (var t = 0; t < c.tags.length; t++) {
          if (String(c.tags[t]).indexOf("omarchy-titlebar") === 0) {
            hasTitlebar = true
            break
          }
        }
      }
      // Hyprland's client `at` excludes the hyprbars titlebar and borders.
      // Reserve all four bar edges (mon.reserved) plus decorations so a window
      // always resizes cleanly beside the bar and above the keyboard.
      var winSafeLeft = safeLeft + borderSize
      var winSafeRight = safeRight - borderSize
      var winSafeTop = safeTop + (hasTitlebar ? titlebarHeight : 0) + borderSize
      var winSafeBottom = safeBottom - borderSize
      if (cx >= winSafeLeft && cx + cw <= winSafeRight && cy >= winSafeTop && cy + ch <= winSafeBottom) continue
      if (!(c.address in nextSaved)) {
        nextSaved[c.address] = { x: cx, y: cy, w: cw, h: ch }
      }
      var winAvailW = Math.max(120, winSafeRight - winSafeLeft)
      var winAvailH = Math.max(120, winSafeBottom - winSafeTop)
      var newW = Math.min(cw, winAvailW)
      var newH = Math.min(ch, winAvailH)
      var newX = Math.max(winSafeLeft, Math.min(cx, winSafeRight - newW))
      var newY = Math.max(winSafeTop, Math.min(cy, winSafeBottom - newH))
      if (newW !== cw || newH !== ch) {
        cmds.push("dispatch hl.dsp.window.resize({ window = \"address:" + c.address + "\", x = " + newW + ", y = " + newH + " })")
      }
      if (newX !== cx || newY !== cy) {
        cmds.push("dispatch hl.dsp.window.move({ window = \"address:" + c.address + "\", x = " + newX + ", y = " + newY + " })")
      }
    }

    root.savedFloating = nextSaved
    if (cmds.length > 0) {
      Quickshell.execDetached(["hyprctl", "--batch", cmds.join(" ; ")])
    }
  }

  function restoreFloatingWindows() {
    var keys = Object.keys(root.savedFloating)
    if (keys.length === 0) return
    var cmds = []
    for (var i = 0; i < keys.length; i++) {
      var addr = keys[i]
      var orig = root.savedFloating[addr]
      if (!orig) continue
      cmds.push("dispatch hl.dsp.window.resize({ window = \"address:" + addr + "\", x = " + Math.round(orig.w) + ", y = " + Math.round(orig.h) + " })")
      cmds.push("dispatch hl.dsp.window.move({ window = \"address:" + addr + "\", x = " + Math.round(orig.x) + ", y = " + Math.round(orig.y) + " })")
    }
    root.savedFloating = ({})
    if (cmds.length > 0) {
      Quickshell.execDetached(["hyprctl", "--batch", cmds.join(" ; ")])
    }
  }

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
      root.enqueueKeySeq(seq)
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
      { label: "Del", type: "key", code: 111, w: 1.0, modStyle: true, repeat: true },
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
      { label: "⌫", type: "key", code: 14, w: 1.8, modStyle: true, repeat: true }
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
      { label: "Space", type: "key", code: 57, w: 7.0, repeat: true },
      { label: "←",     type: "key", code: 105, w: 1.0, modStyle: true, repeat: true },
      { label: "↓",     type: "key", code: 108, w: 1.0, modStyle: true, repeat: true },
      { label: "↑",     type: "key", code: 103, w: 1.0, modStyle: true, repeat: true },
      { label: "→",     type: "key", code: 106, w: 1.0, modStyle: true, repeat: true }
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
      if (!event) return
      var evName = String(event.name)
      if (evName === "openwindow") {
        if (root.keyboardOpen) floatingFitTimer.restart()
        return
      }
      if (evName !== "openlayer" || root.raiseRemapping || root.fabDragging) return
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
          ns === "omarchy-dock" ||
          ns === "omarchy-dock-preview") {
        return
      }
      root.raiseRemapping = true
      raiseTimer.restart()
    }
  }

  // Auto-tuck the floating circle after 4 seconds idle (dims in place, and
  // tucks partially into the left/right edge when parked near that edge).
  Timer {
    id: fabIdleTimer
    interval: 4000
    running: !root.keyboardOpen && !root.fabTucked && !root.fabDragging
    repeat: false
    onTriggered: root.fabTucked = true
  }

  // Draggable floating circle button. The surface spans the screen so dragging
  // stays smooth at full refresh rate without layer-shell reconfigures, while
  // `mask` keeps everything outside the button completely click-/touch-through.
  PanelWindow {
    id: fabWindow
    visible: !root.keyboardOpen && !root.raiseRemapping
    onVisibleChanged: {
      if (!visible) {
        root.fabDragging = false
        fabMouse.dragMoved = false
      }
    }
    color: "transparent"

    anchors {
      top: true
      bottom: true
      left: true
      right: true
    }

    WlrLayershell.namespace: "omarchy-osk-fab"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
    exclusionMode: ExclusionMode.Ignore
    mask: root.fabDragging ? null : fabInputRegion

    Region {
      id: fabInputRegion
      item: fab
    }

    Item {
      id: fabCanvas
      anchors.fill: parent
      onWidthChanged: root.applyPendingFabPosition()
      onHeightChanged: root.applyPendingFabPosition()

      readonly property real maxFabX: Math.max(4, width - fab.width - 4)
      readonly property real maxFabY: Math.max(4, height - fab.height - 4)
      readonly property real baseX: root.fabPlaced
        ? Math.max(4, Math.min(maxFabX, root.fabX))
        : Math.max(4, width - fab.width - 8)
      readonly property real baseY: root.fabPlaced
        ? Math.max(4, Math.min(maxFabY, root.fabY))
        : Math.max(4, Math.round((height - fab.height) / 2))
      readonly property real tuckOffset: {
        if (!root.fabTucked || root.fabDragging) return 0
        if (width - (baseX + fab.width) <= 40) return 26
        if (baseX <= 40) return -26
        return 0
      }

      Rectangle {
        id: fab
        width: 46
        height: 46
        x: fabCanvas.baseX + fabCanvas.tuckOffset
        y: fabCanvas.baseY
        radius: width / 2
        opacity: root.fabDragging ? 1.0 : (root.fabTucked ? 0.30 : 0.92)
        color: fabMouse.pressed ? root.accentColor : root.bgColor
        border.width: 1.5
        border.color: root.accentColor

        Behavior on x {
          enabled: !root.fabDragging
          NumberAnimation { duration: 220; easing.type: Easing.OutCubic }
        }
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
          cursorShape: root.fabDragging ? Qt.ClosedHandCursor : Qt.PointingHandCursor
          hoverEnabled: true
          preventStealing: true

          property real pressCanvasX: 0
          property real pressCanvasY: 0
          property real startFabX: 0
          property real startFabY: 0
          property bool dragMoved: false

          onEntered: {
            root.fabTucked = false
            fabIdleTimer.restart()
          }
          onPressed: function(mouse) {
            root.fabTucked = false
            fabIdleTimer.stop()
            var pt = mapToItem(fabCanvas, mouse.x, mouse.y)
            pressCanvasX = pt.x
            pressCanvasY = pt.y
            startFabX = fabCanvas.baseX
            startFabY = fabCanvas.baseY
            dragMoved = false
          }
          onPositionChanged: function(mouse) {
            if (!pressed) return
            var pt = mapToItem(fabCanvas, mouse.x, mouse.y)
            var dx = pt.x - pressCanvasX
            var dy = pt.y - pressCanvasY
            if (!dragMoved && (Math.abs(dx) > 8 || Math.abs(dy) > 8)) {
              dragMoved = true
              root.fabDragging = true
              root.fabPlaced = true
            }
            if (dragMoved) {
              root.fabX = Math.max(4, Math.min(fabCanvas.maxFabX, startFabX + dx))
              root.fabY = Math.max(4, Math.min(fabCanvas.maxFabY, startFabY + dy))
            }
          }
          onReleased: {
            var wasDrag = dragMoved
            dragMoved = false
            root.fabDragging = false
            if (!wasDrag) {
              root.keyboardOpen = true
            } else {
              root.saveFabPosition()
              fabIdleTimer.restart()
            }
          }
          onCanceled: {
            dragMoved = false
            root.fabDragging = false
            fabIdleTimer.restart()
          }
        }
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
                  preventStealing: true
                  onPressed: {
                    root.sendKey(keyRect.modelData)
                    root.startKeyRepeat(keyRect.modelData)
                  }
                  onReleased: root.stopKeyRepeat()
                  onCanceled: root.stopKeyRepeat()
                }
              }
            }
          }
        }
      }
    }
  }
}
