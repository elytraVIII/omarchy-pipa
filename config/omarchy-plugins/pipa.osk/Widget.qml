import QtQuick
import Quickshell.Io
import qs.Ui
import qs.Commons

BarWidget {
  id: root
  moduleName: "pipa.osk"

  property bool active: false

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Process {
    id: checkProc
    command: ["pgrep", "-x", "wvkbd-mobintl"]
    onExited: function(exitCode) {
      root.active = (exitCode === 0)
    }
  }

  Timer {
    interval: 1500
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: {
      if (!checkProc.running) checkProc.running = true
    }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󰌌"
    active: root.active
    tooltipText: root.active ? "Hide On-Screen Keyboard" : "Show On-Screen Keyboard"
    onPressed: function() {
      root.active = !root.active
      if (root.bar) root.bar.run("setsid /usr/local/bin/pipa-osk-toggle >/dev/null 2>&1 </dev/null &")
    }
  }
}
