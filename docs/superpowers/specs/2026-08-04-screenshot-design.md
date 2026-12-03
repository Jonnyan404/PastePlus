# 截图（Screenshot）功能设计

**Date:** 2026-08-04  
**Status:** Implemented

## Summary

PastePlus 增加区域截图：全局快捷键后捕获鼠标所在屏幕，支持自由框选与 App 窗口吸附；确认选区后可用线、矩形、箭头标注；回车复制到系统剪贴板并写入历史，下载按钮保存 PNG。设置中的圆角与阴影始终套用到复制/下载输出。

## Product decisions

| Item | Choice |
|---|---|
| Selection | Free drag region + window hover/click snap |
| Screen | Mouse-located screen only |
| Capture strategy | Capture full display first, then crop |
| Annotations | Line, rectangle, arrow (stroke only) |
| Confirm | Enter → copy + history; Esc → cancel |
| Download | `NSSavePanel` PNG; stays in session after save |
| Style | Settings: corner radius + shadow toggle; applied on every export |
| History | Explicit ingest on copy (works even if monitoring paused) |
| Default hotkey | ⌥⌘S |
| Permission | Screen Recording (TCC) |

## Architecture

- **Core (`ScreenshotModels.swift`)**: style, annotation model, selection/snap/hit-test/export layout helpers (unit-tested).
- **App (`ScreenshotCaptureController.swift`)**: session lifecycle, display capture, window list, input monitors, copy/save.
- **App (`ScreenshotOverlayView.swift` / overlay panel)**: full-screen dim UI, selection chrome, annotation tools toolbar.
- **App (`ScreenshotRenderer.swift`)**: crop + annotations + corner/shadow → PNG.
- **Wiring**: fourth hotkey in `HotKeyManager`, `AppSettings.screenshotHotKey` / `screenshotStyle`, settings UI + Screen Recording row, `AppDelegate.startScreenshot()`.

## Non-goals (v1)

Cross-display drag, scrolling capture, delay, text/mosaic/pen tools, auto-paste into frontmost app, separate screenshot library.

## Verification

- `swift run PastePlusCoreBehaviorTests`
- `swift build --product PastePlus`
- Manual: permission gate, hotkey, window snap, free drag, annotate, Enter copy + history, download, corner/shadow settings, Esc cancel.
