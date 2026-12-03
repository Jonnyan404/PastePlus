# 录屏自动运镜（Auto Zoom）功能设计

**Date:** 2026-10-23  
**Status:** Approved for implementation  
**Depends on:** 区域录屏（`2026-08-06-screen-record-design.md`）  
**Stack:** NSEvent 监听 + AVFoundation（AVVideoComposition / AVAssetWriter）+ Core Image（纯原生）

## Summary

录制时记录鼠标与键盘遥测，录制结束后离线生成一条镜头轨迹，对临时 MP4 做推拉/平移后再导出。目标是录完即得到带运镜的成片，减少后期剪辑。不提供时间线逐段编辑。

## 参考与许可证

思路参考 Recordly（`src/components/video-editor/timeline/zoomSuggestionUtils.ts` 等）。Recordly 为 **AGPLv3** 且要求派生代码在 UI 与仓库署名，因此本功能**只借鉴思路、独立实现**：不翻译其代码结构，参数自行调校。

Recordly 实际行为备忘（与常见摘要不同）：最终镜头只来自显式点击（dwell 等启发式被过滤）；点击按时间间隔 ≤2500ms 聚类、前后各补 500ms；聚类不看空间距离；焦点取强度最高的点击；相邻镜头间隔 <1.35s 时以平移衔接；镜头内光标离开 25% 安全区才重新对焦。

## Product decisions

| Item | Choice |
|---|---|
| 默认 | **关闭**；录屏面板与设置 → 录屏均可开启；镜头（远 / 标准 / 近，即最大放大倍数）、灵敏度（低 / 标准 / 高，即停止操作后多快拉远：尾部停留 2.0 / 1.2 / 0.6s，操作合并间隔 3.0 / 2.0 / 1.2s） |
| 功能提示 | 录制前设置面板：自动运镜未开启时显示可关闭提示「新功能：自动运镜」（注明仅 MP4、可在设置中开启）+「试试」一键开启；点「试试」或关闭后不再显示（持久化）。一键开启而非跳转设置，避免设置面板被截图遮罩覆盖 |
| 导出 | 开启时**只导出运镜版**，不保留原片 |
| 格式 | 仅 MP4；GIF 忽略此设置（设置面板中注明「仅 MP4」） |
| 无镜头 | 算法未生成任何镜头 → 直接导出原片，无额外耗时 |
| 失败兜底 | 运镜渲染失败 → 导出原片，状态栏提示「自动运镜失败，已导出原始录屏」 |
| 隐私 | 按键只记时间戳，不记内容 |

## Settings

`ScreenRecordSettings` 新增（向后兼容解码，缺省值如下）：

- `autoZoomEnabled: Bool = false`
- `autoZoomIntensity: ScreenRecordAutoZoomIntensity = .standard`（`.light` / `.standard` / `.strong`，最大缩放约 1.5 / 1.8 / 2.2）
- `autoZoomTipDismissed: Bool = false`

## Architecture

### 1. 遥测采集（App：`ScreenRecordTelemetryRecorder`）

- 光标：60Hz 采样，换算为选区内归一化坐标（0~1，top-left），选区外标记不可见。
- 事件：左/右键按下与抬起（含 `clickCount`）、滚轮、按键（仅时间）。
- 时间：`NSEvent.timestamp - startedAt`，与 `ScreenRecordLiveEncoder` 的 `elapsed` 同一时钟。
- 与点击涟漪 / 按键 HUD 的开关解耦：开启自动运镜时总是采集。
- 结果随 `ScreenRecordSession.Result` 返回（新增 `telemetry` 字段），只在内存中保存。

### 2. 运镜算法（Core：`ScreenRecordAutoZoom.swift`，纯函数）

输入：遥测、时长、选区点尺寸、强度。输出：逐帧 `[ScreenRecordCameraKeyframe(t, scale, cx, cy)]`。

1. **保护**：选区短边 < 360pt 或无有效点击 → 返回空（不运镜）；放大后可见短边不少于 240pt。
2. **注意点**：点击；拖拽（按下→抬起位移明显，取起止包围盒）；点击后连续打字（延长所在镜头）。
3. **聚类**：时间间隔 ≤ 2.0s **且**新点落在当前缩放下的可视范围内才合并；空间过远则拆成新镜头。
4. **镜头**：起点 = 首个点击 − 0.7s（提前推进，点击时已到位），终点 = 末次点击 + 1.2s，最短 1.5s；焦点 = 包围盒中心；缩放按包围盒加边距自适应，限制在 [1.4, 强度上限]；视口不越出画面。
5. **衔接**：相邻镜头间隔 < 1.2s → 保持放大并平移，不做推出再推入。
6. **滚动**：持续滚动 > 1s 结束当前镜头。
7. **镜头运动**（见下节）；镜头内光标离开约 25% 安全区时由柔和的临界阻尼弹簧跟随；最后做视口边界钳制。

### 镜头运动（Motion）

- 镜头切换（推近 / 平移 / 拉远）用**定时缓动**：缩放在对数空间插值，中心线性插值，二者共用同一进度，保证路径笔直。
- 曲线 `cubic-bezier(0.35, 0, 0.15, 1)`：短而柔的起步避免整屏突跳，中段快速移动，长减速平稳落地。不用匀速（起停生硬），不用纯 ease-out（首帧整屏突跳）。
- 时长：推近 0.7s，拉远 0.8s，平移 0.45s + 0.25s × 跨越的视野宽度（上限 1.0s）；进入镜头的运动会压缩到在首个点击前落地（不少于 0.35s）。
- 长距离平移（> 1 个视野宽度）中途轻微拉远，最多回退一半缩放（对数空间），让观众看清镜头从哪到哪。
- 镜头内跟随光标用柔和弹簧（ω = 4），适合持续变化的目标。

### 3. 渲染（App：`ScreenRecordAutoZoomRenderer`）

- `AVVideoComposition(asset:applyingCIFiltersWithHandler:)` 按帧查找镜头参数，裁剪并缩放回原尺寸，经 AVAssetWriter 输出，码率沿用 `ScreenRecordQuality`。
- **叠加层后移**：开启运镜时，实时编码阶段不画涟漪和 HUD；后处理阶段再画，涟漪跟随画面变换，HUD 固定在屏幕上。
- **清晰度**：开启运镜时，采集最长边按强度上限放大，但不超过原生像素；成片尺寸不变。
- 支持取消；进度以「正在生成运镜… x%」显示。

### 4. 编排（`ScreenshotCaptureController`）

在 `exportRecordedFrames` 的 MP4 分支中，先执行「遥测 → 镜头轨迹 → 渲染」，再交给现有的 `installFinishedFileOffMain`。临时文件的清理和恢复路径沿用现有逻辑。

## Phases

1. **P1 遥测 + 算法**：Recorder、Core 算法、行为测试；把镜头轨迹摘要写入诊断日志以便调参。用户无感知。
2. **P2 MP4 成片**：渲染器、叠加层后移、提高采集分辨率、设置项和功能提示。可发布。
3. **P3（可选）**：GIF 支持、导出前预览。

## Non-goals (v1)

时间线逐段编辑、同时保存原片、GIF 运镜、运动模糊、光标替换/放大。

## Verification

- Core 行为测试：空遥测得到恒等镜头；时间聚类；空间拆分；平移衔接；缩放上下限；保护条件；弹簧收敛且视口不越界；设置的旧数据解码。
- `swift build --product PastePlus`、`swift run PastePlusCoreBehaviorTests`。
- 手动验证：关闭时行为与旧版一致且显示提示；开启后 MP4 运镜流畅，HUD 位置固定、涟漪对位；GIF 不受影响；取消导出和失败时回退到原片。
