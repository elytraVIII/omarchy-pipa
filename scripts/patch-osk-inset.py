#!/usr/bin/env python3
"""Patch Omarchy shell overlays (Menu, Clipboard, Emojis) to shrink, re-center,
and pass input through above an active on-screen keyboard.

Matches the omacom/omarchy#25689 contract:
  - $XDG_RUNTIME_DIR/omarchy-osk-height accepts `<height>` or `<height> <output>`
    (and `0` when hidden)
  - Installs shell/Commons/OskState.qml and registers it in Commons/qmldir
  - Adds opt-in `respectsOskInset`, `bottomInset`, `usableHeight`, and
    input-region masking to shell/Ui/OverlayWindow.qml
  - Updates Menu.qml, Clipboard.qml, and Emojis.qml (both 4.6.x and quattro)

Idempotent: safe to run repeatedly and from a pacman post-transaction hook.
Pass --check to verify anchors against SHELL_DIR without writing any files.
"""
import argparse
import os
import sys

OSK_STATE_QML = """pragma Singleton
import QtQuick
import Quickshell

// Tracks the bottom screen inset (in logical pixels) reserved by an active
// on-screen keyboard, and optionally the Wayland output name it occupies.
// Any OSK can publish its visible height to $XDG_RUNTIME_DIR/omarchy-osk-height
// as `<height>` or `<height> <output>` (and write `0` when hidden). Uses
// WatchedFile with no polling and no spawned processes.
Singleton {
  id: root

  readonly property string runtimeDir: Quickshell.env("XDG_RUNTIME_DIR") || ""
  readonly property string insetFilePath: runtimeDir ? runtimeDir + "/omarchy-osk-height" : ""

  function parseState(raw) {
    var trimmed = String(raw || "").trim()
    if (!trimmed) return { height: 0, output: "" }
    var match = /^(\\d+)(?:\\s+(\\S+))?$/.exec(trimmed)
    if (!match) return { height: 0, output: "" }
    var parsed = parseInt(match[1], 10)
    if (isNaN(parsed) || parsed <= 0) return { height: 0, output: "" }
    return {
      height: parsed,
      output: match[2] || ""
    }
  }

  function parseInset(raw) {
    return parseState(raw).height
  }

  function insetForScreen(screenName, multiMonitor) {
    var current = insetState
    if (current.height <= 0) return 0
    if (current.output) return screenName && current.output === screenName ? current.height : 0
    return multiMonitor ? 0 : current.height
  }

  readonly property var insetState: parseState(insetFile.text)
  readonly property int bottomInset: insetState.height
  readonly property string output: insetState.output

  function refresh() {
    if (insetFilePath) insetFile.reread()
  }

  readonly property WatchedFile insetFile: WatchedFile {
    path: root.insetFilePath
  }
}
"""


def write_text(path, content, check_only):
    if check_only:
        print(f"would write: {path}")
        return
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(content)
    os.chmod(path, 0o644)
    print(f"patched: {path}")


def patch_osk_state(shell_dir, check_only):
    path = os.path.join(shell_dir, "Commons/OskState.qml")
    if os.path.isfile(path):
        existing = open(path, "r", encoding="utf-8").read()
        if "insetForScreen" in existing:
            print(f"skip (already present): {path}")
            return
    write_text(path, OSK_STATE_QML, check_only)


def patch_qmldir(shell_dir, check_only):
    path = os.path.join(shell_dir, "Commons/qmldir")
    if not os.path.isfile(path):
        print(f"skip (missing): {path}")
        return
    src = open(path, "r", encoding="utf-8").read()
    if "singleton OskState " in src:
        print(f"skip (already patched): {path}")
        return
    anchor = "singleton InputMethodState 1.0 InputMethodState.qml\n"
    if anchor in src:
        src = src.replace(anchor, anchor + "singleton OskState 1.0 OskState.qml\n", 1)
    else:
        src = src.rstrip("\n") + "\nsingleton OskState 1.0 OskState.qml\n"
    write_text(path, src, check_only)


def patch_overlay_window(shell_dir, check_only):
    path = os.path.join(shell_dir, "Ui/OverlayWindow.qml")
    if not os.path.isfile(path):
        print(f"skip (missing): {path}")
        return
    src = open(path, "r", encoding="utf-8").read()
    if "readonly property int topInset:" in src:
        print(f"skip (already patched): {path}")
        return

    # Upgrade v1 (bottomInset-only) patch in place to also reserve topInset
    if "respectsOskInset" in src:
        old_block = "  readonly property int usableHeight: Math.max(0, height - bottomInset)\n"
        new_block = (
            "  // Top inset reserved by a top bar (e.g. omarchy-bar) from Hyprland's\n"
            "  // monitor reserved array [left, top, right, bottom].\n"
            "  readonly property int topInset: {\n"
            "    if (!targetMonitor || !targetMonitor.lastIpcObject || !targetMonitor.lastIpcObject.reserved) return 0\n"
            "    return Math.max(0, Math.round(targetMonitor.lastIpcObject.reserved[1] || 0))\n"
            "  }\n"
            "  readonly property int usableHeight: Math.max(0, height - topInset - bottomInset)\n"
        )
        old_mask = "    height: window.usableHeight\n"
        new_mask = "    height: Math.max(0, window.height - window.bottomInset)\n"
        if old_block not in src or old_mask not in src:
            print(f"WARN: {path} unexpected v1 layout; skipping topInset upgrade", file=sys.stderr)
            return
        src = src.replace(old_block, new_block, 1).replace(old_mask, new_mask, 1)
        write_text(path, src, check_only)
        return

    replacements = [
        (
            "  property int shownKeyboardFocus: WlrKeyboardFocus.Exclusive\n",
            "  property int shownKeyboardFocus: WlrKeyboardFocus.Exclusive\n"
            "\n"
            "  // Whether this overlay yields the bottom OSK strip to pass taps through to\n"
            "  // WlrLayer.Top keyboards. Overlays opt in once they size/position within\n"
            "  // usableHeight so lower controls on unadapted overlays stay clickable.\n"
            "  property bool respectsOskInset: false\n"
            "\n"
            "  // Bottom inset reserved by an active on-screen keyboard (logical pixels).\n"
            "  // The fullscreen scrim still covers the entire output; overlay cards size\n"
            "  // and position themselves within [topInset, height - bottomInset].\n"
            "  readonly property int liveScreenCount: {\n"
            "    var count = 0\n"
            "    for (var i = 0; i < Quickshell.screens.length; i++) {\n"
            "      if (isRealScreen(Quickshell.screens[i])) count++\n"
            "    }\n"
            "    return count\n"
            "  }\n"
            "  readonly property int bottomInset: {\n"
            "    if (!targetScreen) return 0\n"
            "    var raw = Commons.OskState.insetForScreen(targetScreen.name, liveScreenCount > 1)\n"
            "    return Math.min(raw, Math.max(0, Math.round(height * 0.75)))\n"
            "  }\n"
            "  // Top inset reserved by a top bar (e.g. omarchy-bar) from Hyprland's\n"
            "  // monitor reserved array [left, top, right, bottom].\n"
            "  readonly property int topInset: {\n"
            "    if (!targetMonitor || !targetMonitor.lastIpcObject || !targetMonitor.lastIpcObject.reserved) return 0\n"
            "    return Math.max(0, Math.round(targetMonitor.lastIpcObject.reserved[1] || 0))\n"
            "  }\n"
            "  readonly property int usableHeight: Math.max(0, height - topInset - bottomInset)\n",
        ),
        (
            "    if (shown) Hyprland.refreshMonitors()\n",
            "    if (shown) {\n"
            "      Hyprland.refreshMonitors()\n"
            "      Commons.OskState.refresh()\n"
            "    }\n",
        ),
        (
            "  WlrLayershell.layer: shownLayer\n"
            "  WlrLayershell.keyboardFocus: shownKeyboardFocus\n",
            "  // Let taps in the reserved OSK strip pass through to keyboards running on\n"
            "  // WlrLayer.Top (e.g. unpatched squeekboard or wvkbd) instead of being caught\n"
            "  // by an opted-in overlay's fullscreen surface.\n"
            "  mask: window.respectsOskInset && window.bottomInset > 0 ? usableInputRegion : null\n"
            "  WlrLayershell.layer: shownLayer\n"
            "  WlrLayershell.keyboardFocus: shownKeyboardFocus\n"
            "\n"
            "  Region {\n"
            "    id: usableInputRegion\n"
            "    x: 0\n"
            "    y: 0\n"
            "    width: window.width\n"
            "    height: Math.max(0, window.height - window.bottomInset)\n"
            "  }\n",
        ),
    ]
    missing = []
    for old, new in replacements:
        if old not in src:
            missing.append(old.strip())
            continue
        src = src.replace(old, new, 1)
    if missing:
        print(f"WARN: {path} missing anchors: {missing}", file=sys.stderr)
        return
    write_text(path, src, check_only)


def patch_menu(shell_dir, check_only):
    path = os.path.join(shell_dir, "plugins/menu/Menu.qml")
    if not os.path.isfile(path):
        print(f"skip (missing): {path}")
        return
    src = open(path, "r", encoding="utf-8").read()
    if "oskInsetFile" in src:
        print(f"skip (legacy patch present — reinstall omarchy package to migrate): {path}")
        return
    if "onTopInsetChanged:" in src:
        print(f"skip (already patched): {path}")
        return

    # Upgrade v1 patch in place to respect panel.topInset
    if "respectsOskInset: true" in src:
        v1_upgrades = [
            (
                "var top = panel.cardTop >= 0 ? panel.cardTop : Style.gapsOut",
                "var top = panel.cardTop >= 0 ? panel.cardTop : panel.topInset + Style.gapsOut",
            ),
            (
                "var available = panel.usableHeight - top - Style.gapsOut - root.contentMargin * 2 - root.headerHeight - root.contentSpacing",
                "var available = panel.topInset + panel.usableHeight - top - Style.gapsOut - root.contentMargin * 2 - root.headerHeight - root.contentSpacing",
            ),
            (
                "readonly property int centeredTop: Math.max(Style.gapsOut, Math.round((usableHeight - root.cardHeight) / 2))",
                "readonly property int centeredTop: Math.max(topInset + Style.gapsOut, topInset + Math.round((usableHeight - root.cardHeight) / 2))",
            ),
            (
                "    onBottomInsetChanged: { cardTop = -1; maxRowsHeight = -1 }\n",
                "    onBottomInsetChanged: { cardTop = -1; maxRowsHeight = -1 }\n"
                "    onTopInsetChanged: { cardTop = -1; maxRowsHeight = -1 }\n",
            ),
            (
                "    MouseArea {\n"
                "      anchors { top: parent.top; left: parent.left; right: parent.right }\n"
                "      height: panel.usableHeight\n"
                "      onClicked: root.cancel()\n"
                "    }\n",
                "    MouseArea {\n"
                "      anchors { top: parent.top; left: parent.left; right: parent.right }\n"
                "      height: panel.topInset + panel.usableHeight\n"
                "      onClicked: root.cancel()\n"
                "    }\n",
            ),
            (
                "height: Math.min(root.cardHeight, panel.usableHeight - Style.gapsOut - panel.effectiveCardTop)",
                "height: Math.min(root.cardHeight, panel.topInset + panel.usableHeight - Style.gapsOut - panel.effectiveCardTop)",
            ),
        ]
        changed = 0
        for old, new in v1_upgrades:
            if old in src:
                src = src.replace(old, new)
                changed += 1
        if changed == 0:
            print(f"WARN: {path} v1 topInset upgrade matched 0 snippets", file=sys.stderr)
            return
        write_text(path, src, check_only)
        return

    replacements = [
        # Opt into OverlayWindow OSK input masking
        (
            '    WlrLayershell.namespace: "omarchy-menu"\n',
            '    respectsOskInset: true\n'
            '    WlrLayershell.namespace: "omarchy-menu"\n',
        ),
        # Unfreeze cardTop/maxRowsHeight when bottomInset or topInset changes
        (
            "    onShownChanged: if (!shown) { cardTop = -1; maxRowsHeight = -1 }\n",
            "    onShownChanged: if (!shown) { cardTop = -1; maxRowsHeight = -1 }\n"
            "    onBottomInsetChanged: { cardTop = -1; maxRowsHeight = -1 }\n"
            "    onTopInsetChanged: { cardTop = -1; maxRowsHeight = -1 }\n",
        ),
        # Constrain backdrop dismiss MouseArea above OSK
        (
            "    MouseArea {\n"
            "      anchors.fill: parent\n"
            "      onClicked: root.cancel()\n"
            "    }\n",
            "    MouseArea {\n"
            "      anchors { top: parent.top; left: parent.left; right: parent.right }\n"
            "      height: panel.topInset + panel.usableHeight\n"
            "      onClicked: root.cancel()\n"
            "    }\n",
        ),
    ]
    # 4.6.x layout replacements (each skipped harmlessly if quattro syntax is used)
    optional_replacements = [
        (
            "panel.height - Style.gapsOut * 2)",
            "panel.usableHeight - Style.gapsOut * 2)",
        ),
        (
            "var top = panel.cardTop >= 0 ? panel.cardTop : Style.gapsOut",
            "var top = panel.cardTop >= 0 ? panel.cardTop : panel.topInset + Style.gapsOut",
        ),
        (
            "var available = panel.height - top - Style.gapsOut - root.contentMargin * 2 - root.headerHeight - root.contentSpacing",
            "var available = panel.topInset + panel.usableHeight - top - Style.gapsOut - root.contentMargin * 2 - root.headerHeight - root.contentSpacing",
        ),
        (
            "var room = panel.cardTop >= 0 && !panel.button ? panel.height - panel.cardTop - Style.gapsOut : panel.room",
            "var room = panel.cardTop >= 0 && !panel.button ? panel.topInset + panel.usableHeight - panel.cardTop - Style.gapsOut : panel.room",
        ),
        (
            "readonly property int centeredTop: Math.max(Style.gapsOut, Math.round((height - root.cardHeight) / 2))",
            "readonly property int centeredTop: Math.max(topInset + Style.gapsOut, topInset + Math.round((usableHeight - root.cardHeight) / 2))",
        ),
        (
            "readonly property int room: height - Style.gapsOut * 2 - (button && !button.vertical ? barThickness : 0)",
            "readonly property int room: usableHeight - Style.gapsOut * 2 - (button && !button.vertical ? barThickness : 0)",
        ),
        (
            "besideButton(at.y, button.height, card.height, height))",
            "besideButton(at.y, button.height, card.height, topInset + usableHeight))",
        ),
        (
            'besideBar("top", card.height, height))',
            'besideBar("top", card.height, topInset + usableHeight))',
        ),
        (
            "height: Math.min(root.cardHeight, panel.height - Style.gapsOut - panel.effectiveCardTop)",
            "height: Math.min(root.cardHeight, panel.topInset + panel.usableHeight - Style.gapsOut - panel.effectiveCardTop)",
        ),
        (
            "height: Math.min(root.cardHeight, panel.button ? panel.room : panel.height - Style.gapsOut - panel.effectiveCardTop)",
            "height: Math.min(root.cardHeight, panel.button ? panel.room : panel.topInset + panel.usableHeight - Style.gapsOut - panel.effectiveCardTop)",
        ),
    ]

    missing = []
    for old, new in replacements:
        if old not in src:
            missing.append(old.strip())
            continue
        src = src.replace(old, new, 1)
    applied_optional = 0
    for old, new in optional_replacements:
        if old in src:
            src = src.replace(old, new)
            applied_optional += 1
    if missing or applied_optional == 0:
        print(f"WARN: {path} missing anchors: {missing} (layout matches: {applied_optional})", file=sys.stderr)
        return
    write_text(path, src, check_only)


def patch_centered_card(shell_dir, rel_path, max_height_expr, namespace, dismiss_call, check_only):
    path = os.path.join(shell_dir, rel_path)
    if not os.path.isfile(path):
        print(f"skip (missing): {path}")
        return
    src = open(path, "r", encoding="utf-8").read()
    if "oskInsetFile" in src:
        print(f"skip (legacy patch present — reinstall omarchy package to migrate): {path}")
        return
    if "panel.topInset + Math.round((panel.usableHeight - height) / 2)" in src:
        print(f"skip (already patched): {path}")
        return

    # Upgrade v1 patch in place to respect panel.topInset
    if "respectsOskInset: true" in src:
        old_y = "      y: Math.max(Style.gapsOut, Math.round((panel.usableHeight - height) / 2))\n"
        new_y = "      y: Math.max(panel.topInset + Style.gapsOut, panel.topInset + Math.round((panel.usableHeight - height) / 2))\n"
        old_h = "      height: panel.usableHeight\n"
        new_h = "      height: panel.topInset + panel.usableHeight\n"
        if old_y not in src or old_h not in src:
            print(f"WARN: {path} unexpected v1 layout; skipping topInset upgrade", file=sys.stderr)
            return
        src = src.replace(old_y, new_y, 1).replace(old_h, new_h, 1)
        write_text(path, src, check_only)
        return

    replacements = [
        (
            f"  property int cardHeight: Math.min({max_height_expr}, panel.height - Style.gapsOut * 2)\n",
            f"  property int cardHeight: Math.min({max_height_expr}, panel.usableHeight - Style.gapsOut * 2)\n",
        ),
        (
            f'    WlrLayershell.namespace: "{namespace}"\n',
            f'    respectsOskInset: true\n'
            f'    WlrLayershell.namespace: "{namespace}"\n',
        ),
        (
            f"    MouseArea {{\n"
            f"      anchors.fill: parent\n"
            f"      onClicked: {dismiss_call}\n"
            f"    }}\n",
            f"    MouseArea {{\n"
            f"      anchors {{ top: parent.top; left: parent.left; right: parent.right }}\n"
            f"      height: panel.topInset + panel.usableHeight\n"
            f"      onClicked: {dismiss_call}\n"
            f"    }}\n",
        ),
        (
            "      anchors.centerIn: parent\n",
            "      anchors.horizontalCenter: parent.horizontalCenter\n"
            "      y: Math.max(panel.topInset + Style.gapsOut, panel.topInset + Math.round((panel.usableHeight - height) / 2))\n",
        ),
    ]
    missing = []
    for old, new in replacements:
        if old not in src:
            missing.append(old.strip())
            continue
        src = src.replace(old, new, 1)
    if missing:
        print(f"WARN: {path} missing anchors: {missing}", file=sys.stderr)
        return
    write_text(path, src, check_only)


def patch_app_grid(shell_dir, check_only):
    path = os.path.join(shell_dir, "plugins/dock/AppGrid.qml")
    if not os.path.isfile(path):
        print(f"skip (missing): {path}")
        return
    src = open(path, "r", encoding="utf-8").read()
    if "panel.height - panel.bottomInset - height - Style.gapsOut" in src:
        print(f"skip (already patched): {path}")
        return

    # Upgrade v2 patch in place to clamp appGridMenu popup above OSK and below top bar
    if "panel.topInset + Math.round((panel.usableHeight - height) / 2)" in src:
        old_popup_y = "      y: Math.min(root.menuPoint.y, panel.height - height - Style.gapsOut)\n"
        new_popup_y = "      y: Math.max(panel.topInset + Style.gapsOut, Math.min(root.menuPoint.y, panel.height - panel.bottomInset - height - Style.gapsOut))\n"
        if old_popup_y not in src:
            print(f"skip (already patched): {path}")
            return
        src = src.replace(old_popup_y, new_popup_y, 1)
        write_text(path, src, check_only)
        return

    # Upgrade v1 patch in place to respect panel.topInset
    if "respectsOskInset: true" in src:
        old_y = "      y: Math.max(root.verticalMargin, Math.round((panel.usableHeight - height) / 2))\n"
        new_y = "      y: Math.max(panel.topInset + root.verticalMargin, panel.topInset + Math.round((panel.usableHeight - height) / 2))\n"
        old_h = "      height: panel.usableHeight\n"
        new_h = "      height: panel.topInset + panel.usableHeight\n"
        if old_y not in src or old_h not in src:
            print(f"WARN: {path} unexpected v1 layout; skipping topInset upgrade", file=sys.stderr)
            return
        src = src.replace(old_y, new_y, 1).replace(old_h, new_h, 1)
        old_popup_y = "      y: Math.min(root.menuPoint.y, panel.height - height - Style.gapsOut)\n"
        new_popup_y = "      y: Math.max(panel.topInset + Style.gapsOut, Math.min(root.menuPoint.y, panel.height - panel.bottomInset - height - Style.gapsOut))\n"
        if old_popup_y in src:
            src = src.replace(old_popup_y, new_popup_y, 1)
        write_text(path, src, check_only)
        return

    replacements = [
        (
            "  readonly property int cardHeight: Math.min(panel.height - screenMargin * 2, inset * 2 + headerHeight + headerSpacing + visibleRows * cellHeight)\n",
            "  readonly property int verticalMargin: panel.bottomInset > 0 ? Style.gapsOut : screenMargin\n"
            "  readonly property int cardHeight: Math.min(Math.max(0, panel.usableHeight - verticalMargin * 2), inset * 2 + headerHeight + headerSpacing + visibleRows * cellHeight)\n",
        ),
        (
            '    WlrLayershell.namespace: "omarchy-dock-apps"\n',
            '    respectsOskInset: true\n'
            '    WlrLayershell.namespace: "omarchy-dock-apps"\n',
        ),
        (
            "    MouseArea {\n"
            "      anchors.fill: parent\n"
            "      acceptedButtons: Qt.LeftButton | Qt.RightButton\n",
            "    MouseArea {\n"
            "      anchors { top: parent.top; left: parent.left; right: parent.right }\n"
            "      height: panel.topInset + panel.usableHeight\n"
            "      acceptedButtons: Qt.LeftButton | Qt.RightButton\n",
        ),
        (
            "      anchors.centerIn: parent\n",
            "      anchors.horizontalCenter: parent.horizontalCenter\n"
            "      y: Math.max(panel.topInset + root.verticalMargin, panel.topInset + Math.round((panel.usableHeight - height) / 2))\n",
        ),
        (
            "      y: Math.min(root.menuPoint.y, panel.height - height - Style.gapsOut)\n",
            "      y: Math.max(panel.topInset + Style.gapsOut, Math.min(root.menuPoint.y, panel.height - panel.bottomInset - height - Style.gapsOut))\n",
        ),
    ]
    missing = []
    for old, new in replacements:
        if old not in src:
            missing.append(old.strip())
            continue
        src = src.replace(old, new, 1)
    if missing:
        print(f"WARN: {path} missing anchors: {missing}", file=sys.stderr)
        return
    write_text(path, src, check_only)


LOCK_OSK_QML = """import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons

// In-process on-screen keyboard for Omarchy's WlSessionLock screen.
// Shown ONLY when no real physical keyboard is connected (detected via
// Commons.InputDevices + `hyprctl -j devices`). Types directly into LockView
// with no ydotool or /dev/uinput involvement.
Item {
  id: root

  property bool lockActive: false
  // Default true until the probe finishes so the OSK never flashes when a
  // physical keyboard is already attached.
  property bool hasPhysicalKeyboard: true
  property bool oskOpen: false
  property bool shiftActive: false
  property bool capsActive: false
  property bool repeatHeld: false

  readonly property bool upper: shiftActive !== capsActive
  readonly property bool available: !hasPhysicalKeyboard
  readonly property bool active: available && oskOpen
  readonly property int panelHeight: Math.min(320, Math.max(240, Math.round(height * 0.36)))
  readonly property int keyRadius: Math.max(6, Style.cornerRadius > 0 ? Style.cornerRadius : 8)
  readonly property color bgColor: Commons.Color.lock.background
  readonly property color fgColor: Commons.Color.lock.text
  readonly property color accentColor: Commons.Color.accent
  readonly property color errorColor: Commons.Color.lock.textError
  readonly property color borderColor: Commons.Color.lock.borderActive
  readonly property color keyBg: Qt.rgba(fgColor.r, fgColor.g, fgColor.b, 0.10)
  readonly property color keyBgPressed: Qt.rgba(accentColor.r, accentColor.g, accentColor.b, 0.35)
  readonly property color modBg: Qt.rgba(fgColor.r, fgColor.g, fgColor.b, 0.18)
  readonly property color keyBorder: Qt.rgba(fgColor.r, fgColor.g, fgColor.b, 0.16)
  readonly property string uiFont: Style.font.family || "monospace"

  signal typeText(string ch)
  signal backspace()
  signal clearAll()
  signal submit()

  readonly property var nonKeyboardPattern: /^(hl-virtual-keyboard|ydotoold-virtual-device|gpio-keys|pm8941_pwrkey|pm8941_resin|power-button|sleep-button|lid-switch|video-bus)|(-headset-jack|-wmi-hotkeys|-wireless-radio-control)(-\\d+)?$/i

  function probeKeyboards() {
    if (!keyboardProbeProc.running) keyboardProbeProc.running = true
  }

  function applyKeyboardList(raw) {
    var data
    try { data = JSON.parse(raw || "{}") } catch (e) { return }
    var kbs = data && Array.isArray(data.keyboards) ? data.keyboards : []
    var foundReal = false
    for (var i = 0; i < kbs.length; i++) {
      var name = String((kbs[i] && kbs[i].name) || "")
      if (!name) continue
      if (nonKeyboardPattern.test(name)) continue
      if (/virtual-keyboard|ydotool/i.test(name)) continue
      foundReal = true
      break
    }
    var wasAvailable = !root.hasPhysicalKeyboard
    root.hasPhysicalKeyboard = foundReal
    if (foundReal) {
      root.oskOpen = false
      root.stopRepeat()
    } else if (!wasAvailable && root.lockActive) {
      root.oskOpen = true
    }
  }

  onLockActiveChanged: {
    if (lockActive) {
      root.probeKeyboards()
    } else {
      root.stopRepeat()
      root.shiftActive = false
    }
  }

  Connections {
    target: Commons.InputDevices
    function onChanged() {
      if (root.lockActive) root.probeKeyboards()
    }
  }

  Process {
    id: keyboardProbeProc
    command: ["hyprctl", "-j", "devices"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyKeyboardList(text)
    }
  }

  property var repeatDef: null

  Timer {
    id: repeatDelayTimer
    interval: 360
    repeat: false
    onTriggered: {
      if (root.repeatDef && root.active) {
        root.pressKey(root.repeatDef)
        repeatTimer.start()
      }
    }
  }

  Timer {
    id: repeatTimer
    interval: 55
    repeat: false
    onTriggered: {
      if (root.repeatDef && root.active) {
        root.pressKey(root.repeatDef)
        repeatTimer.restart()
      }
    }
  }

  function startRepeat(def) {
    root.stopRepeat()
    if (!root.lockActive || !def || !def.repeat) return
    root.repeatDef = def
    repeatDelayTimer.start()
  }

  function stopRepeat() {
    repeatDelayTimer.stop()
    repeatTimer.stop()
    root.repeatDef = null
  }

  Component.onCompleted: if (root.lockActive) root.probeKeyboards()
  Component.onDestruction: root.stopRepeat()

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
    return false
  }

  function pressKey(def) {
    if (!def) return
    if (def.type === "close") {
      root.oskOpen = false
      root.stopRepeat()
      return
    }
    if (!root.lockActive) return
    if (def.type === "mod") {
      if (def.mod === "shift") root.shiftActive = !root.shiftActive
      else if (def.mod === "caps") root.capsActive = !root.capsActive
      return
    }
    if (def.type === "backspace") {
      root.backspace()
      return
    }
    if (def.type === "clear") {
      root.clearAll()
      root.shiftActive = false
      return
    }
    if (def.type === "enter") {
      root.shiftActive = false
      root.stopRepeat()
      root.submit()
      return
    }
    if (def.type === "space") {
      root.typeText(" ")
      root.shiftActive = false
      return
    }
    if (def.type === "char") {
      var ch = def.sym ? (root.shiftActive ? def.upper : def.lower) : (root.upper ? def.upper : def.lower)
      root.typeText(ch)
      root.shiftActive = false
    }
  }

  readonly property var rows: [
    [
      { lower: "`", upper: "~", type: "char", sym: true, w: 1.0 },
      { lower: "1", upper: "!", type: "char", sym: true, w: 1.0 },
      { lower: "2", upper: "@", type: "char", sym: true, w: 1.0 },
      { lower: "3", upper: "#", type: "char", sym: true, w: 1.0 },
      { lower: "4", upper: "$", type: "char", sym: true, w: 1.0 },
      { lower: "5", upper: "%", type: "char", sym: true, w: 1.0 },
      { lower: "6", upper: "^", type: "char", sym: true, w: 1.0 },
      { lower: "7", upper: "&", type: "char", sym: true, w: 1.0 },
      { lower: "8", upper: "*", type: "char", sym: true, w: 1.0 },
      { lower: "9", upper: "(", type: "char", sym: true, w: 1.0 },
      { lower: "0", upper: ")", type: "char", sym: true, w: 1.0 },
      { lower: "-", upper: "_", type: "char", sym: true, w: 1.0 },
      { lower: "=", upper: "+", type: "char", sym: true, w: 1.0 },
      { label: "⌫", type: "backspace", w: 1.8, modStyle: true, repeat: true }
    ],
    [
      { label: "Clear", type: "clear", w: 1.4, modStyle: true },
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
      { lower: "[", upper: "{", type: "char", sym: true, w: 1.0 },
      { lower: "]", upper: "}", type: "char", sym: true, w: 1.0 },
      { lower: "\\\\", upper: "|", type: "char", sym: true, w: 1.4 }
    ],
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
      { lower: ";", upper: ":", type: "char", sym: true, w: 1.0 },
      { lower: "'", upper: "\\"", type: "char", sym: true, w: 1.0 },
      { label: "Enter", type: "enter", w: 2.1, modStyle: true }
    ],
    [
      { label: "⇧ Shift", type: "mod", mod: "shift", w: 2.2, modStyle: true },
      { lower: "z", upper: "Z", type: "char", w: 1.0 },
      { lower: "x", upper: "X", type: "char", w: 1.0 },
      { lower: "c", upper: "C", type: "char", w: 1.0 },
      { lower: "v", upper: "V", type: "char", w: 1.0 },
      { lower: "b", upper: "B", type: "char", w: 1.0 },
      { lower: "n", upper: "N", type: "char", w: 1.0 },
      { lower: "m", upper: "M", type: "char", w: 1.0 },
      { lower: ",", upper: "<", type: "char", sym: true, w: 1.0 },
      { lower: ".", upper: ">", type: "char", sym: true, w: 1.0 },
      { lower: "/", upper: "?", type: "char", sym: true, w: 1.0 },
      { label: "⇧", type: "mod", mod: "shift", w: 1.6, modStyle: true }
    ],
    [
      { label: "Space", type: "space", w: 9.0, repeat: true },
      { label: "✕", type: "close", w: 1.4, closeStyle: true }
    ]
  ]

  // Subtle toggle button shown only when no physical keyboard is connected and
  // the lockscreen OSK is closed.
  Rectangle {
    visible: root.available && !root.oskOpen
    width: 52
    height: 52
    radius: width / 2
    anchors.right: parent.right
    anchors.bottom: parent.bottom
    anchors.margins: 24
    color: toggleMouse.pressed ? root.accentColor : Qt.rgba(root.bgColor.r, root.bgColor.g, root.bgColor.b, 0.90)
    border.width: 1.5
    border.color: root.borderColor

    Text {
      anchors.centerIn: parent
      text: "󰌌"
      font.family: root.uiFont
      font.pixelSize: 22
      color: toggleMouse.pressed ? root.bgColor : root.fgColor
    }

    MouseArea {
      id: toggleMouse
      anchors.fill: parent
      onClicked: root.oskOpen = true
    }
  }

  // On-screen keyboard docked to the bottom of the lock screen surface.
  Rectangle {
    id: panel
    visible: root.active
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.bottom: parent.bottom
    anchors.leftMargin: 10
    anchors.rightMargin: 10
    anchors.bottomMargin: 10
    height: root.panelHeight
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
                        ? Qt.rgba(root.errorColor.r, root.errorColor.g, root.errorColor.b, 0.25)
                        : (isMod ? root.modBg : root.keyBg)))

              border.width: 1
              border.color: isModOn
                ? root.accentColor
                : (isClose
                    ? Qt.rgba(root.errorColor.r, root.errorColor.g, root.errorColor.b, 0.65)
                    : root.keyBorder)

              Text {
                anchors.centerIn: parent
                text: root.keyLabel(keyRect.modelData)
                font.family: root.uiFont
                font.pixelSize: keyRect.modelData.type === "char" ? 18 : 14
                font.bold: keyRect.isModOn || keyRect.isClose
                color: keyRect.isModOn
                  ? root.bgColor
                  : (keyRect.isClose ? root.errorColor : root.fgColor)
              }

              MouseArea {
                id: keyMouse
                anchors.fill: parent
                enabled: root.lockActive || keyRect.isClose
                preventStealing: true
                onPressed: {
                  root.pressKey(keyRect.modelData)
                  root.startRepeat(keyRect.modelData)
                }
                onReleased: root.stopRepeat()
                onCanceled: root.stopRepeat()
              }
            }
          }
        }
      }
    }
  }
}
"""


def patch_lock_view(shell_dir, check_only):
    osk_path = os.path.join(shell_dir, "plugins/lock/LockOsk.qml")
    if os.path.isfile(osk_path) and open(osk_path, "r", encoding="utf-8").read() == LOCK_OSK_QML:
        print(f"skip (already present): {osk_path}")
    else:
        write_text(osk_path, LOCK_OSK_QML, check_only)

    path = os.path.join(shell_dir, "plugins/lock/LockView.qml")
    if not os.path.isfile(path):
        print(f"skip (missing): {path}")
        return
    src = open(path, "r", encoding="utf-8").read()
    new_lock_osk = (
        "    LockOsk {\n"
        "      id: lockOsk\n"
        "      anchors.fill: parent\n"
        "      lockActive: root.inputEnabled && !root.authenticatingPassword\n"
        "      onTypeText: function(ch) {\n"
        "        if (!root.inputEnabled || root.authenticatingPassword) return\n"
        "        root.wakeRequested()\n"
        "        if (root.failureMessage.length > 0) root.clearFailureRequested()\n"
        "        root.passwordTextEdited(root.passwordText + ch)\n"
        "      }\n"
        "      onBackspace: {\n"
        "        if (!root.inputEnabled || root.authenticatingPassword) return\n"
        "        root.wakeRequested()\n"
        "        if (root.passwordText.length > 0)\n"
        "          root.passwordTextEdited(root.passwordText.slice(0, -1))\n"
        "      }\n"
        "      onClearAll: {\n"
        "        if (!root.inputEnabled || root.authenticatingPassword) return\n"
        "        root.wakeRequested()\n"
        "        root.passwordTextEdited(\"\")\n"
        "      }\n"
        "      onSubmit: {\n"
        "        if (!root.inputEnabled || root.authenticatingPassword) return\n"
        "        root.wakeRequested()\n"
        "        var submitted = root.passwordText\n"
        "        root.passwordTextEdited(\"\")\n"
        "        if (submitted.length > 0) root.submitPassword(submitted)\n"
        "      }\n"
        "    }\n"
    )
    old_lock_osk = (
        "    LockOsk {\n"
        "      id: lockOsk\n"
        "      anchors.fill: parent\n"
        "      lockActive: root.inputEnabled && !root.authenticatingPassword\n"
        "      onTypeText: function(ch) {\n"
        "        root.wakeRequested()\n"
        "        root.passwordTextEdited(root.passwordText + ch)\n"
        "      }\n"
        "      onBackspace: {\n"
        "        root.wakeRequested()\n"
        "        if (root.passwordText.length > 0)\n"
        "          root.passwordTextEdited(root.passwordText.slice(0, -1))\n"
        "      }\n"
        "      onClearAll: {\n"
        "        root.wakeRequested()\n"
        "        root.passwordTextEdited(\"\")\n"
        "      }\n"
        "      onSubmit: {\n"
        "        root.wakeRequested()\n"
        "        var submitted = root.passwordText\n"
        "        root.passwordTextEdited(\"\")\n"
        "        if (submitted.length > 0) root.submitPassword(submitted)\n"
        "      }\n"
        "    }\n"
    )
    if "LockOsk {" in src:
        if "if (!root.inputEnabled || root.authenticatingPassword) return" in src:
            print(f"skip (already patched): {path}")
            return
        if old_lock_osk not in src:
            print(f"WARN: {path} unexpected existing LockOsk block; skipping upgrade", file=sys.stderr)
            return
        src = src.replace(old_lock_osk, new_lock_osk, 1)
        write_text(path, src, check_only)
        return

    replacements = [
        (
            "    BorderSurface {\n"
            "      id: inputField\n"
            "      width: root.fieldWidth\n"
            "      height: root.fieldHeight\n"
            "      anchors.centerIn: parent\n",
            "    BorderSurface {\n"
            "      id: inputField\n"
            "      width: root.fieldWidth\n"
            "      height: root.fieldHeight\n"
            "      anchors.horizontalCenter: parent.horizontalCenter\n"
            "      anchors.verticalCenter: parent.verticalCenter\n"
            "      anchors.verticalCenterOffset: lockOsk.active ? -Math.round(lockOsk.panelHeight / 2) : 0\n",
        ),
        (
            "      horizontalAlignment: Text.AlignHCenter\n"
            "    }\n"
            "  }\n"
            "}\n",
            "      horizontalAlignment: Text.AlignHCenter\n"
            "    }\n"
            "\n"
            + new_lock_osk
            + "  }\n"
            "}\n",
        ),
    ]
    missing = []
    for old, new in replacements:
        if old not in src:
            missing.append(old.strip())
            continue
        src = src.replace(old, new, 1)
    if missing:
        print(f"WARN: {path} missing anchors: {missing}", file=sys.stderr)
        return
    write_text(path, src, check_only)


def main():
    parser = argparse.ArgumentParser(description="Apply omarchy-osk bottom-inset patch to omarchy-shell.")
    parser.add_argument("shell_dir", nargs="?", default="/usr/share/omarchy/shell")
    parser.add_argument("--check", action="store_true", help="Verify anchors without modifying files")
    args = parser.parse_args()

    patch_osk_state(args.shell_dir, args.check)
    patch_qmldir(args.shell_dir, args.check)
    patch_overlay_window(args.shell_dir, args.check)
    patch_menu(args.shell_dir, args.check)
    patch_centered_card(
        args.shell_dir,
        "plugins/clipboard/Clipboard.qml",
        "Style.space(600)",
        "omarchy-clipboard",
        "root.close()",
        args.check,
    )
    patch_centered_card(
        args.shell_dir,
        "plugins/emojis/Emojis.qml",
        "Style.space(500)",
        "omarchy-emojis",
        "root.dismiss()",
        args.check,
    )
    patch_app_grid(args.shell_dir, args.check)
    patch_lock_view(args.shell_dir, args.check)


if __name__ == "__main__":
    main()
