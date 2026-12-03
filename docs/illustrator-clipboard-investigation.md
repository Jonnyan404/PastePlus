# Illustrator 编组图稿经 PastePlus 后变成图片

排查日期：2026-11-20。基线：`d5b6750`，macOS 版本 `0.18.14 (243)`。

## 结论与边界

用户提供的元素尺寸为 331×99。尺寸本身不足以支持“超过大小限制”的判断，应优先检查原始剪贴板格式是否提供、是否完整保存，以及实际使用的是粘贴还是拖放。

基线代码有两条能导致相同结果的路径，本分支已修复：

1. **历史采集降级。** 任一非通用格式无法读取，或整份原生快照超过预算，采集会放弃整份快照，继续保存普通图片。此记录之后粘贴只会写回 PNG/JPEG/TIFF。提示在历史面板中显示 4 秒后消失，没有随记录保存；用户复制时没有打开面板，通常看不到提示。甚至可能已经成功读取 Illustrator 的主要格式，仅另一项非通用格式不可读，仍会整份降级。
2. **晾衣架原生拖放只携带位图。** 即使历史中已保存原生快照，`ClotheslineDragPayload.draggingItem(for:)` 的图片分支也只声明一个位图格式。目标应用接受拖放后，`endLift` 直接返回，不执行恢复原生快照的粘贴流程。此路径与图稿尺寸无关。

双击、回车、菜单“粘贴”和模拟 ⌘V 会经过 `ClipboardCoordinator.writeRecord`；带 `.source` 标记的记录会恢复原生快照，附件缺失或损坏时返回失败，不继续粘贴预览。因此不能把“所有历史粘贴必然丢图层”作为结论。

本机没有安装 Illustrator，也没有用户图稿或该次复制的格式清单；以上是代码确认的风险路径，尚未确认用户此次具体命中了哪一条。测试中的原生字节是模拟数据，不能证明真实 Illustrator 图稿的编组结构一定可以恢复。

## 证据

- 基线 `Sources/PastePlus/ClipboardMonitor.swift`：`poll()` 只读系统剪贴板；图片优先级为 PNG → JPEG → TIFF；`capture` 抛错后 `pasteboardData` 仍为 `nil`，继续入库。单纯保持 PastePlus 运行，没有选择历史或其他写入动作时，这段监控不会主动把系统剪贴板改成图片。
- `Sources/PastePlusCore/ClipboardPasteboardSnapshot.swift`：按 item 和 type 顺序保存原始字节；任何非通用格式返回 `nil` 都会中止快照。通用格式读取失败则跳过。没有 Illustrator 专用格式白名单。
- `Sources/PastePlusCore/ClipboardHistoryLimits.swift`：默认单张预算 10 MiB，包含预览和快照；331×99 不是字节数。原生数据、PDF、其他位图表示和序列化开销也会参与预算。没有实际字节数前，不应把预算视为此次根因。
- `Sources/PastePlus/AppState.swift`：`showClipboardFeedback` 在 4 秒后清空提示。
- 基线 `Sources/PastePlus/ClotheslineDragSourceView.swift` 与 `Sources/PastePlus/ClotheslineHistoryPanelView.swift`：原生拖放只提供预览，目标接受即结束。
- `68c8068` 首次加入可编辑图稿保存，`58159e3` 随后加入失败时只存图片的降级，二者已包含在 `0.18.10`。修复前保存的历史没有源数据，升级不能补回，需要重新复制。

## 在反馈机器上定位

先记下 PastePlus 与 Illustrator 版本，以及入口是 ⌘V、历史双击/回车，还是晾衣架拖放。

1. 退出 PastePlus，从 Illustrator 重新复制同一组，直接 ⌘V 到新文档，检查是否仍可编辑。若此时已经是图片，先检查 Illustrator 的剪贴板处理设置、目标操作和其他剪贴板工具。
2. 启动 PastePlus，重新复制同一组，直接 ⌘V，再从历史用双击/回车粘贴，最后单独测试拖放。不要用升级前的旧历史代替新复制。
3. 用只读脚本记录“原始复制”和“历史重新复制/粘贴后”的格式与哈希。先启动命令，再切回 Illustrator 复制，避免复制终端命令污染待检查的内容：

   ```bash
   swift Scripts/inspect-clipboard.swift --wait > /tmp/pasteplus-illustrator-before.txt
   ```

   如需采集 PastePlus 写回后的内容，先启动同一命令，再在 60 秒内切回目标应用并从历史粘贴：

   ```bash
   swift Scripts/inspect-clipboard.swift --wait > /tmp/pasteplus-illustrator-after.txt
   diff -u /tmp/pasteplus-illustrator-before.txt /tmp/pasteplus-illustrator-after.txt
   ```

脚本输出每个项目的类型、可读性、字节数、SHA-256，以及常见位图的像素尺寸，不输出剪贴板正文、不写回系统剪贴板。读取会请求源应用兑现延迟格式；`unchanged=false` 表示期间剪贴板又被修改，结果需要重采。`representationBytes` 是原始表示的合计，不等于预览去重和编码后的预算用量。拖放使用独立剪贴板，此脚本采集的是系统剪贴板，不能拿它的“after”结果证明拖放格式正确。

判断方式：

- 原始复制有 Adobe/PDF/其他原生格式，历史粘贴后只剩位图：检查采集降级或旧记录；小尺寸时优先找 `unreadable`。
- 原生格式和哈希在历史粘贴前后相同，但 Illustrator 仍变成图片：需要真实应用验证格式选择、剪贴板偏好、跨文档行为，以及原生数据是否依赖源应用内部状态。
- 双击/回车可编辑，拖放变图片：命中已确认的拖放缺口。
- 未经历史操作的直接 ⌘V 也变图片：当前监控没有主动覆写路径，需对比退出 PastePlus 时的行为，不能直接归因于历史写回。

## 本分支修复

1. **拖放恢复原始数据。** `ClipboardPasteboardSnapshot.restoredItems` 供粘贴和拖放共用，对 `.source` 记录构造全部原始项目和格式，仅拖影使用预览图。快照缺失或损坏时终止拖放，并通过历史面板提示重新复制。普通图片继续使用延迟读取，不引入额外的整图同步加载。
2. **采集失败不再降级为图片。** 原生数据不可读或超预算时不入库，保留当前系统剪贴板，提示直接 ⌘V 或重新复制。README 同步说明新行为。旧版已经保存为纯位图的历史仍无法恢复图层。
3. **记录失败格式。** `unreadableRepresentation(type:)` 带出具体格式名，写入现有诊断日志；超预算日志记录预览字节数、预算和来源 bundle ID。日志不记录图稿内容，不增加格式白名单或盲目放宽默认预算。

仍需用户机器的清单确认是否有可忽略的非必要元数据，或只有额外位图耗尽了预算。该兼容性调整不应在缺乏真实格式证据时猜测实施。

修复验收必须在真实 Illustrator 中覆盖：331×99 编组、路径/文字/透明效果、同文档及跨文档、复制其他内容后再从历史恢复、应用重启后的恢复、双击/回车与拖放，并验证对象仍可编辑及编组关系符合源应用直接粘贴的结果。纯位图来源的记录仍应正常粘贴。

## 本分支验证

- `swift run --build-system native PastePlusCoreBehaviorTests --clipboard-source-data`：验证多项目、多格式、延迟数据、不可读格式、预算、持久化与清理；新增 331×99 TIFF + 旧式 `Adobe Illustrator 15.0` / `AICB` 格式的字节级往返检查，确认 AppKit 动态类型别名没有在该模拟路径丢失，采集不改写剪贴板；新增共享项目恢复方法的多项目逐字节检查。
- `bash Scripts/check-clipboard-pipeline.sh`：在临时源码副本替换剪贴板和数据目录，直接检查实际监控、持久化、写回与拖放载荷构造。不可读原生格式与预算不足时均不入库；完整源数据入库后，所有拖放项目与格式逐字节一致；源附件损坏或缺失时不回退预览，写回失败不覆盖剪贴板；普通 TIFF 入库、延迟拖放数据读取正常。检查不访问用户数据库或系统剪贴板，不启动真实拖放会话。
- `swift Scripts/inspect-clipboard.swift --self-test`：仅使用独立临时剪贴板，检查小尺寸 TIFF、旧式 Adobe 类型、不可读格式和只读输出。
- 上述定向检查、应用层检查、脚本自测、`swift run --build-system native PastePlusCoreBehaviorTests` 完整行为测试和 `swift build --build-system native --product PastePlus` 均已通过。构建有截图控制器中已存在的 `ImplicitStrongCapture` 警告，与本次排查无关。应用层检查沿用现有截图检查脚本的原生链接方式，该构建选项有弃用提示。
- `Scripts/build-app.sh` 构建成功；`codesign --verify --deep --strict dist/PastePlus.app` 通过，Bundle ID 为 `local.pasteplus`，签名为规定的 Developer ID，启用 Hardened Runtime。此内部验证包沿用 `0.18.14 (243)`，没有递增版本、覆盖安装或公证分发。
- 尚未在真实 Illustrator 上验收，不能将模拟数据往返等同于真实图稿的编组、字体和效果验证。本分支不安装或发布新版本。
