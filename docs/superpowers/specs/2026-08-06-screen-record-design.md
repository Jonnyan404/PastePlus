# 区域录屏（GIF / MP4）功能设计

**Date:** 2026-08-06  
**Status:** Approved for implementation  
**Depends on:** 区域截图（选区 + 标注工具栏）  
**Capture stack:** ScreenCaptureKit + AVFoundation + ImageIO（纯原生）

## Summary

在截图标注工具栏增加「录屏」：按固定时长与帧率录制选区实时画面，结束后导出 GIF 或 MP4。成片合成鼠标点击涟漪与左下角按键 HUD。不进剪贴板历史；不把截图标注烧进视频。

## Product decisions

| Item | Choice |
|---|---|
| 触发 | 标注工具栏「录屏」 |
| 时长 | 固定 X 秒；到点结束；可提前停止导出；Esc 取消 |
| 导出 | 录完选 GIF/MP4 → NSSavePanel |
| 点击效果 | 默认开；选区内点击涟漪 |
| 按键 HUD | 默认开；选区左下角胶囊；需输入监控权限，缺失时降级 |
| 光标 | SCStream showsCursor，可关 |
| 权限 | 屏幕录制必选；输入监控仅按键 HUD |

## Defaults

- duration: 5s (1…30)
- fps: 15 (10/15/24/30)
- GIF max edge: 800px
- showsCursor / showClickEffects / showKeyHUD: true

## Architecture

- Core: `ScreenRecordModels`（settings、ClickPulse、KeyChip、geometry、纯函数）
- App: `ScreenRecordSession`（SCStream）、`ScreenRecordInputOverlay`、`ScreenRecordCompositor`、`ScreenRecordExporter`
- `ScreenshotCaptureController` phase 编排 + 工具栏/HUD

叠加在采帧后合成，不画在被排除的本 app 窗口上。

## Non-goals (v1)

音频、历史库、独立热键、跨屏、无限时长、ffmpeg、标注烧录。

## Verification

- Core behavior tests for clamp / overlay math / geometry
- Manual: permission, exclude self UI, click/key overlays, GIF+MP4 open
