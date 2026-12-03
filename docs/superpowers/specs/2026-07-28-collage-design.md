# 拼图（Collage）功能设计

**Date:** 2026-07-28  
**Status:** Implemented

## Summary

PastePlus 增加独立拼图窗口：从剪贴板历史图片中选取内容，按预设比例与分割模板合成 PNG，支持复制、导出与 1x/2x/3x 分辨率。入口为可自定义全局快捷键，以及历史面板在「图片」筛选时的顶部「拼图」按钮。窗口居中直接打开，不使用侧滑抽屉。

## Product decisions

| Item | Choice |
|---|---|
| Window | Centered standalone panel (`FloatingPanelController`, no drawer presentation) |
| Fill interaction | Click-to-fill next empty slot **and** drag-onto-slot replace |
| Output | PNG only |
| Resolution base | Height 1080 @ 1x; width follows aspect; scale multiplies both |
| Incomplete collage | Export/copy allowed; empty slots remain transparent |
| Image source | History records with `kind == .image` and readable `imagePath` |
| Default template | `1x1-4` (four-up) |
| Default scale | 2x |
| Default hotkey | ⌥⌘P |

## Architecture

- **Core (`CollageModels.swift`)**: templates, export size math, fill/reassign policies (unit-tested).
- **App UI (`CollagePanelView.swift`)**: left image rail, center canvas, right template list, top toolbar.
- **App render (`CollageRenderer.swift`)**: AppKit bitmap composition → PNG.
- **Wiring**: `HotKeyManager` third hotkey, `AppSettings.collageHotKey`, settings recorder, `AppDelegate.showCollagePanel()`, history image-tab button.

## Templates (v1)

Presets include 16:9 (1 / 2-col / 3-col), 3:4 (1 / 2-row / 3-row / 2-col), 1:1 (1 / 4 / 9), 4:3 (1 / 2-col), 9:16 (1 / 2-row / 3-row). No gutters in v1; slot images use center-crop aspect fill.

## Non-goals (v1)

Custom template editor, per-slot pan/zoom, JPEG, Finder drop, auto-save collage into history.

## Verification

- `swift run PastePlusCoreBehaviorTests`
- `swift build --product PastePlus`
- Manual: hotkey toggle, settings apply/reset, history image-tab entry, click + drag fill, copy/export at 1x/2x/3x, transparent empty slots.
