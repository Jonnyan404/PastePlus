# 截图网页 / Electron 元素吸附设计

**Date:** 2026-08-13
**Status:** Approved for implementation
**Depends on:** 区域截图框选 + 现有 `ScreenshotUIElementDetector`（原生 AX hit-test）

## Summary

框选阶段把「控件吸附」从原生 AppKit/SwiftUI 扩到 Chrome / Edge / Arc / Brave 以及多数 Electron（VS Code、Slack、Discord、Cursor）。手段仍是 macOS Accessibility：先按进程唤醒 Chromium 的 AX 树，hit-test 落在大块 `AXWebArea` 时再做**有硬上限**的子树下钻。

**这是锦上添花。** 任何超时、预算打满、对方不响应，都立刻放弃，退回现有窗口吸附。禁止为提高命中率而加长等待、扫整页、或让目标浏览器一直挂着完整 AX 树。

## Product decisions

| Item | Choice |
|---|---|
| 范围 | Chromium 浏览器 + Electron；不接 CDP / 视觉模型 / HTML 解析 |
| 粒度 | 与现在原生一致：优先按钮、链接、输入框等；否则有意义的容器；不吸单个字 |
| 失败 | `nil` → 窗口高亮，行为与今天完全相同 |
| 权限 | 现有辅助功能；未授权则整段检测跳过 |
| 性能姿态 | 宁可漏吸，不可卡 overlay、不可撑爆 Chrome 内存 |

## Why it fails today

Chromium 默认不建网页 AX 树。`AXUIElementCopyElementAtPosition` 往往只碰到整块 `AXWebArea`，而检测器会丢掉面积 ≥ 窗口 92% 的框，于是网页/套壳内部控件全部吸不到。

Chromium 的正式开关是对目标进程设置 `AXManualAccessibility = true`（老 Electron 偶发只认 `AXEnhancedUserInterface`）。

## Performance and memory (hard constraints)

功能服从预算。预算打满视为失败，不是重试理由。

| Budget | Limit | Rationale |
|---|---|---|
| AX messaging timeout | **0.08s**（保持现状） | 目标挂死时不得拖住 overlay |
| Wall time per `detect` | **≤ 120ms** 后停，返回当前最佳或 `nil` | 悬停防抖已是 140ms；检测本身必须短 |
| 首次唤醒额外等待 | **禁止固定 sleep**；仅当第一次 hit-test 为空时立刻再打一次，不再第三次 | 建树是对方进程的事；漏一次下一帧悬停再试 |
| Parent walk | 深度 **8**（现状） | 原生路径不变 |
| Child descent | 仅无优先角色时；深度 **≤ 10**；访问节点 **≤ 32**；单节点检查子节点 **≤ 24** | 禁止 `kAXChildren` 扫整页 |
| 候选数组 | **≤ 32** | 不缓存 AX 树、不持有 `AXUIElement` 出函数 |
| 并发 | 同一时间最多 **1** 次 detect（现有 Task 取消即可） | 指针一动就取消，结果丢弃 |
| 唤醒范围 | **只对指针所在窗口的 pid**；每个 pid 每会话最多尝试一次 Manual、一次 Enhanced | 禁止预热所有窗口 |
| Enhanced 回退 | **仅** Manual 之后仍无可用元素时 | 避免对普通 App 打开 VoiceOver 式增强 |
| 会话结束 | **必须恢复**我们改过的 AX 属性 | 不把完整网页 AX 树留给 Chrome / Electron |

### Memory rules

- PastePlus 侧：detect 返回后不保留任何 `AXUIElement`、子节点数组、整页 role 列表。进程级状态只允许 `Set<pid_t>` + 每个 pid 一份「我们是否改过、改前值」（几个布尔/可选布尔）。
- 目标进程侧：若读到 `AXManualAccessibility` / `AXEnhancedUserInterface` **已经是 true**（用户开了 VoiceOver 或自己开了无障碍），**不改、不关**。
- 若是我们设成 true 的，离开 `.selecting` 时写回原值（通常是 false）。崩溃无法恢复，接受（锦上添花，不为此做守护进程）。
- 禁止在指针移动时反复开关这些属性（抖比漏吸更贵）。

### Overlay safety

- 检测继续在现有 `Task.detached` 里跑；主线程只做调度和写 `hoverUIElement`。
- 超时、取消、预算打满都不得抛错到 UI。
- 目标无响应时 `AXUIElementSetMessagingTimeout` 保证单次调用有上限。

## Architecture

- **Core（新建纯函数，建议 `ScreenshotUIElementPolicy`）**
  - 角色集合：ignored / preferred / container / `AXStaticText`（leaf text）
  - `pickBestCandidate`（候选已按深→浅）：第一个 preferred；否则第一个非 container 且非 static text；否则第一个合法 container；**有其它候选就不选 static text**
  - `shouldDescend(role)`：无优先命中且角色是 `AXWebArea` / `AXGroup` / `AXScrollArea` 等容器
  - 面积比、最小边长：保持 0.92 / 6pt
- **App `ScreenshotUIElementDetector`**
  - 会话级 wake/restore。只记录「我们改过的 pid + 改前值」
  - `detect`：wake → hit-test → parent walk →（需要时）预算内下钻 → pick → 必要时 Enhanced 再走一轮（仍受 120ms 总预算约束）
- **App `ScreenshotCaptureController`**
  - 防抖、取消、`hoverUIElement` 绘制不变
  - 进入 `.selecting` 不预热；离开 `.selecting`（进入标注、取消、换屏、teardown）时 restore

不按 bundle id 识别 Electron。不解析 DOM。不连远程调试端口。

## Detection flow

```
guard AX trusted
application = AXUIElementCreateApplication(pid)
timeout 0.08s
maybeSet(AXManualAccessibility, true)   // once per pid per session; skip if already true

hit = CopyElementAtPosition
if hit == nil && justWoke && wall time remaining {
    hit = CopyElementAtPosition          // 立刻再打一次，不 sleep、不第三次
}
if hit == nil { return nil }

candidates = parentWalk(hit, depth 8)    // 深→浅，与现在一致
if pickBest(preferred) { return it }

if wall time remaining
   && shouldDescend(hit or nearest container ancestor) {
    descend children with point filter + caps
}
if let best = pickBest(candidates) { return best }

if never tried Enhanced for this pid && wall time remaining && still no candidate {
    maybeSet(AXEnhancedUserInterface, true)
    // Enhanced 后只允许再一次 hit-test + parent walk，不再下钻
}
return pickBest or nil
```

坐标转换、`usableRect` 裁剪、整窗过滤保持现状。`pickBest` 的角色优先级与现网一致（同一套 preferred / container）；候选按深→浅追加，因此「第一个 preferred」仍是最贴指针的控件。下钻只补充子节点，不改这套排序。

## Non-goals (v1)

- Safari 专项优化（它一般已有树；本次不单独加预热）
- Canvas / WebGL / 无语义 div 的视觉框选
- 单词级 / 字符级吸附
- 用 CDP、扩展或注入脚本读 DOM
- 截图会话外常驻唤醒 Chrome
- 为提高召回而放宽超时或拿掉节点上限

## Testing

行为测试（Core）：

- 链接内 static text + `AXLink` → 选 link
- static text + `AXGroup` 卡片、无按钮 → 选 group，不选字
- 仅有接近整窗的 `AXWebArea` → `nil`
- 优先角色与更大容器同时存在 → 选更小的优先角色
- 候选超过 32 个时 pick 仍稳定且不依赖输入顺序之外的隐式状态

手动：

- Chrome 普通网页按钮 / 链接 / 输入框
- 同一 Chrome 进程第二次悬停不应明显比原生慢
- Electron（VS Code 或 Slack）工具栏按钮
- Esc / 确认进入标注后，Chrome 辅助功能树不应被我们一直开着（Activity / `chrome://accessibility` 可抽查）
- 未授权辅助功能时行为与现在一致
- 原生 App 吸附与现在一致（不误开 Enhanced）

## Verification commands

- `swift run PastePlusCoreBehaviorTests`
- `swift build --product PastePlus`
