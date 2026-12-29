#!/usr/bin/env python3
"""Patch Omarchy overlay menus (Menu, Clipboard, Emojis) to shrink and
re-center above omarchy-osk when $XDG_RUNTIME_DIR/omarchy-osk-height > 0.

Idempotent: skips files that already contain 'oskInsetFile'.
"""
import os
import sys

SHELL_DIR = sys.argv[1] if len(sys.argv) > 1 else "/usr/share/omarchy/shell"


def patch_menu(path):
    if not os.path.isfile(path):
        print(f"skip (missing): {path}")
        return
    src = open(path, "r", encoding="utf-8").read()
    if "oskInsetFile" in src:
        print(f"skip (already patched): {path}")
        return

    anchor_inject = "  property int layoutSerial: 0\n"
    inject = (
        anchor_inject
        + "  // omarchy-osk-inset: shrink and re-center above the on-screen keyboard\n"
        + "  property int oskInset: {\n"
        + "    var v = parseInt((oskInsetFile.text || '0').trim(), 10)\n"
        + "    return isNaN(v) || v < 0 ? 0 : v\n"
        + "  }\n"
        + "  readonly property int usableHeight: Math.max(200, panel.height - oskInset)\n"
        + "  onOskInsetChanged: { panel.cardTop = -1; panel.maxRowsHeight = -1 }\n"
        + "  WatchedFile {\n"
        + "    id: oskInsetFile\n"
        + "    path: (Quickshell.env('XDG_RUNTIME_DIR') || '/tmp') + '/omarchy-osk-height'\n"
        + "  }\n"
    )
    if anchor_inject not in src:
        print(f"WARN: anchor not found in {path}")
        return
    src = src.replace(anchor_inject, inject, 1)

    replacements = [
        (
            "panel.height - Style.gapsOut * 2)",
            "root.usableHeight - Style.gapsOut * 2)",
        ),
        (
            "var available = panel.height - top - Style.gapsOut - root.contentMargin * 2 - root.headerHeight - root.contentSpacing",
            "var available = root.usableHeight - top - Style.gapsOut - root.contentMargin * 2 - root.headerHeight - root.contentSpacing",
        ),
        (
            "return Math.min(available, Math.round(panel.height * 0.7))",
            "return Math.min(available, Math.round(root.usableHeight * 0.7))",
        ),
        (
            "readonly property int centeredTop: Math.max(Style.gapsOut, Math.round((height - root.cardHeight) / 2))",
            "readonly property int centeredTop: Math.max(Style.gapsOut, Math.round((root.usableHeight - root.cardHeight) / 2))",
        ),
        (
            "height: Math.min(root.cardHeight, panel.height - Style.gapsOut - panel.effectiveCardTop)",
            "height: Math.min(root.cardHeight, root.usableHeight - Style.gapsOut - panel.effectiveCardTop)",
        ),
    ]
    for old, new in replacements:
        if old not in src:
            print(f"WARN: expected snippet missing in {path}: {old}")
        src = src.replace(old, new)

    open(path, "w", encoding="utf-8").write(src)
    print(f"patched: {path}")


def patch_centered_card(path, max_height_expr):
    if not os.path.isfile(path):
        print(f"skip (missing): {path}")
        return
    src = open(path, "r", encoding="utf-8").read()
    if "oskInsetFile" in src:
        print(f"skip (already patched): {path}")
        return

    anchor_inject = f"  property int cardHeight: Math.min({max_height_expr}, panel.height - Style.gapsOut * 2)\n"
    inject = (
        "  // omarchy-osk-inset: shrink and re-center above the on-screen keyboard\n"
        + "  property int oskInset: {\n"
        + "    var v = parseInt((oskInsetFile.text || '0').trim(), 10)\n"
        + "    return isNaN(v) || v < 0 ? 0 : v\n"
        + "  }\n"
        + "  readonly property int usableHeight: Math.max(200, panel.height - oskInset)\n"
        + "  WatchedFile {\n"
        + "    id: oskInsetFile\n"
        + "    path: (Quickshell.env('XDG_RUNTIME_DIR') || '/tmp') + '/omarchy-osk-height'\n"
        + "  }\n"
        + f"  property int cardHeight: Math.min({max_height_expr}, root.usableHeight - Style.gapsOut * 2)\n"
    )
    if anchor_inject not in src:
        print(f"WARN: anchor not found in {path}")
        return
    src = src.replace(anchor_inject, inject, 1)

    old_center = "      anchors.centerIn: parent\n"
    new_center = (
        "      anchors.horizontalCenter: parent.horizontalCenter\n"
        + "      y: Math.max(Style.gapsOut, Math.round((root.usableHeight - height) / 2))\n"
    )
    if old_center not in src:
        print(f"WARN: center anchor missing in {path}")
    src = src.replace(old_center, new_center, 1)

    open(path, "w", encoding="utf-8").write(src)
    print(f"patched: {path}")


if __name__ == "__main__":
    patch_menu(os.path.join(SHELL_DIR, "plugins/menu/Menu.qml"))
    patch_centered_card(os.path.join(SHELL_DIR, "plugins/clipboard/Clipboard.qml"), "Style.space(600)")
    patch_centered_card(os.path.join(SHELL_DIR, "plugins/emojis/Emojis.qml"), "Style.space(500)")
