# 长截图（Scrolling Capture）设计

**Date:** 2026-08-12
**Status:** Approved for implementation
**Depends on:** 区域截图 + 区域录屏（SCStream / click-through chrome）

## Summary

在截图标注工具栏增加「长截图」：隐藏冻结 overlay 后，用户在固定选区内手动滚动底层内容；App 以 SCStream 高频采帧，通过多区域平移配准只保留有可信重叠的新内容条带，成功后回到标注态（全套工具），失败/取消丢弃并恢复原冻结会话。

## Product decisions

| Item | Choice |
|---|---|
| 入口 | `annotating` 工具栏「长截图」 |
| 滚动 | 仅手动 |
| 成功后 | 标注 + 复制/下载/贴图/OCR |
| 失败/取消 | 丢弃条带，恢复原会话 + toast |
| 触顶 | 成功截断 + 提示 |
| 权限 | 仅屏幕录制 |

## Architecture

- **Core (`ScrollingCaptureModels`)**: 策略常量、RGBA 条带、overlap 搜索、纵向 stitch、纯函数可测
- **App (`ScrollingCaptureSession`)**: SCStream 区域采帧、可信锚点、缺口恢复、非重叠条带接纳
- **App (`ScrollingCaptureVisionAligner`)**: Vision 五区域平移投票 + 高置信整帧回退
- **App (`ScreenshotCaptureController`)**: phase `scrollingCapture`、chrome、完成/失败/换图
- **App (`ScreenshotOverlayView`)**: 工具栏按钮、长截 HUD；长图会话 fit 居中展示（禁用改选区）

## Capture policy

- 目标 30 fps，SCStream 队列深度 6，`showsCursor = false`，排除本 app
- 每帧先生成 96 px 宽、保留全部纵向像素的配准图；仅接纳帧才转换完整 RGBA
- 小位移不推进锚点，让滚动量相对上一个可信帧累计；无重叠、反向滚动也绝不推进锚点
- 检测到缺口时禁止完成；用户回滚至可信重叠后自动恢复
- 最大 512 条带 / 合成高度 16384 px → 触顶自动完成（截断成功）

## Stitch

- Vision 对五个纵向位置的区域做平移配准，4/5 一致时接纳；否则要求区域与整帧结果一致或整帧置信度 ≥ 0.9
- 横向漂移 ≤ 3 px，至少保留 16% 视窗重叠；纯 Swift 多列行特征以 coarse-to-fine + 多数稳健误差作为回退
- 仅成功的向下延伸更新可信锚点；每帧只保存新出现的底部像素条带
- 相邻可信帧底部若存在连续稳定且有视觉结构的固定栏，则从正文中保留一次，完成时仅追加在长图末尾
- 完成时一次性原样连接可信条带，不再次估算 overlap，不羽化相邻正文行

## Long-image annotate

- `isLongImageSession`：源图换成长图，选区在屏幕上 **aspect-fit 居中** 展示整图
- 标注仍用归一化坐标；导出时按整幅长图 crop（不依赖屏幕 fit 矩形映射到错误像素）

## Non-goals (v1)

自动滚动、横向拼接、跨屏、复杂侧边/局部 sticky 去除、独立热键、滚动过程中标注。

## Verification

- Core stitch behavior tests（快速 84% 位移、固定头尾、精确条带组装、无接缝改写）
- `swift build --product PastePlus`
- Manual: 慢滚成功、快滚触发缺口且禁止完成、回滚恢复、固定底栏只出现一次、取消恢复、成功后标注导出

## Algorithm references

- [Apple Vision `VNTranslationalImageRegistrationRequest`](https://developer.apple.com/documentation/vision/vntranslationalimageregistrationrequest) / `VNImageTranslationAlignmentObservation`
- [Apple ScreenCaptureKit `SCStreamConfiguration`](https://developer.apple.com/documentation/screencapturekit/scstreamconfiguration) 的 `minimumFrameInterval` / `queueDepth`
- [OpenCV motion analysis](https://docs.opencv.org/4.x/d7/df3/group__imgproc__motion.html) 的 `phaseCorrelate` 和 normalized template matching（平移、峰值响应与置信度思路）
- [ScrollSnap `VisionOffsetEstimator`](https://github.com/Brkgng/ScrollSnap/blob/main/ScrollSnap/Managers/StitchingManager.swift)（macOS / Swift 同类实现的区域一致性与可靠参考帧策略）
