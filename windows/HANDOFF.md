# Windows 版开发交接

给接手 Windows 版开发的人（或 agent）看：与 mac 的差异、接下来做什么、在 Windows 上踩过的坑。
环境安装、编译发布、验证清单见 [README.md](README.md)；界面设计规范见 [DESIGN.md](DESIGN.md)；与 mac 的对齐情况见 [PARITY.md](PARITY.md)。

**完成一个阶段就更新“后续计划”；踩到新坑就补进“踩过的坑”。**

---

## 1. 与 mac 的差异

- 删除确认框按用户要求放在面板内（与 mac 0.18.12 一致），未使用 DESIGN 第 8 节原先的 `ContentDialog`；确认按钮写「删除」，条数显示在说明里。设置里的「清空历史」也用同一确认框，mac 用系统 NSAlert。
- 「发送反馈」不能像 mac 用 Mail 自动附带日志：mailto 不支持附件，改为同时打开日志文件夹，由用户拖入。
- 托盘面板 360×440，比 mac 菜单栏面板宽；左右键在文本 / 收藏 / 待办 / 二维码标签里仍切换标签（Windows 已有习惯），图片网格里移动选择。
- 钉图反馈提示：mac 在钉图窗口内显示轻量自动消失 HUD 胶囊，Windows 沿用系统通知（`Notifier`），同时钉图菜单额外保留与 Windows 历史卡片一致的「加入拼图」入口，且新建收藏夹浮层通过临时放开 `SetWindowRgn` 客户区并包一层纯色半透明底板显示（不在 `TransparentBackdrop` 上使用 `RoundedShadow`）。
- 晾衣架重开与收藏夹拖拽：重新呼出晾衣架且搜索框非空时，Windows 会自动展开悬浮工具条（因 Windows 收起胶囊不含搜索框，与 `CanCollapseToolbar` 一致，区别于 macOS 始终展示 `PanelSearchField`）；从晾衣架收藏夹弹窗（`FolderGridWindow`）拖出卡片时，弹窗通过 `WS_EX_LAYERED | WS_EX_TRANSPARENT`（`LWA_ALPHA = 64`）变淡并点击穿透。


## 2. 后续计划

用户最新顺序（2026-11-10）：移除详细信息 → x64 支持 → 0.3.0 只做托盘多标签 → 截图及后续版本 → 最后待办与二维码。

后续各阶段按 2026-11-14 的 x64 打包标准验收，不再依赖本机虚拟机；下列已完成阶段的运行验证是历史记录。

本次优先项：晾衣架连续 Tab 闪退修复已随 0.10.2 发布（x64 打包、安装启动与连续 Tab 回归均通过），等待用户在原机器上确认不再退出；见“当前进度”。

1. **风险验证（已完成）**：晾衣架需要的两项能力已在 WinUI 3 上验证——
   - 透明窗口背景（卡片直接悬在桌面上）；
   - 点击穿透（横杆区和工具条以外的区域，点击落到下层应用；使用 `SetWindowRgn`，拖动期间才临时开启整窗点穿）。
   结论：真透明与跨进程点穿可用，无需半透明深色条退路；实现和边界见“当前进度”。
2. **晾衣架形态（已完成，待本人验收）**：对照 mac `Sources/PastePlus/Clothesline*.swift`——横杆、木夹子、按记录 ID 固定的随机倾角、悬停摆正放大、
   选中夹子变强调色、入场弹簧摆动、收起式工具条胶囊；点穿后以用户最后点进的应用为粘贴目标；
   拖拽卡片到其他应用（接收拖放就直接放入，不接收则切到落点应用模拟粘贴）；设置 → 通用 → “历史面板形态”切换（卡片栏 / 晾衣架）。
3. **其余历史增强与更新机制（已完成）**：收藏、快速操作、上下贴靠、右侧信息、分架构打包与签名更新的本地完整升级。
4. **0.9.0 本轮交付已完成**：截图进阶、长截图、拼图、录屏、点击运镜、待办与二维码，以及 macOS 对齐自检和补充轮均已完成当前 x64 打包验收。平台跳过项、简化项和未验证项见 `PARITY.md`。后续由本人试用后处理反馈，不把 1.0 稳定性、ARM64 包或正式发布当成本次已完成；发布仍待本人授权（main 已于 2026-11-16 合并）。
5. **0.10.0 对齐与性能（已发布，2026-11-19）**：见“当前进度”第一段；剩余差距（设计软件私有剪贴板格式、晾衣架拖出文件载荷、跨屏选区、拼图 / 钉图实时换主题、HDR）在 PARITY.md。
6. **截图贴图清晰度（已合并 main，2026-11-20）**：`fix/windows-pin-image-clarity` 已补原始像素显示与定向检查；待做 x64 打包、Windows PNG 编解码检查与 Win11 1080p 实机对比，尚未发布。
7. **截图复制入历史（已合并 main，2026-11-20）**：`fix/windows-screenshot-history` 待完成 x64 打包；Windows 上分别检查普通截图 / 标注截图 / 长截图复制后进入晾衣架，重复复制不产生多条记录。打包与运行验证完成后再决定合并和发布。
8. **文件保存位置、截图钉图入历史与钉图动态右键菜单（分支 `feat/pin-history-and-save-dir`）**：
   - 新增共享设置键 `exportDirectoryPath`（空值回落系统「下载」文件夹，不可写或无效路径自动回落），在「设置 › 通用 › 文件保存」统一管理「图片与下载位置」「录屏保存位置」「录屏每次询问保存位置」，从「录屏」分区迁出「保存」分组；接入截图/长截图保存、钉图下载/另存、历史下载、快速操作下载、拼图/二维码导出、OCR 保存 TXT 以及录屏「每次询问」默认目录。
   - 截图与长截图钉图直接调用 `HistoryService.IngestImageAsync` 写入历史（不覆盖系统剪贴板、暂停监听仍入库、遵循收集模式、超预算降级为未关联钉图），`HistoryStore.Upsert` 返回规范记录、`FindById` 按主键实时查询，并将 `recordId` 关联到所有钉图入口（截图钉图 + 历史/托盘/收藏夹/快速操作钉图）。
   - `PinWindow` 改为动态 `ContextRequested` + `ShouldConstrainToRootBounds = false` 菜单（避免 `SetWindowRgn` 裁切），支持复制原记录、下载、另存为 PNG、一键 OCR 识别并复制、加入拼图、打开链接、实时收藏/取消收藏、收藏到（含免裁切的新建收藏夹浮层）、恢复原始尺寸、从历史中删除并关闭与关闭钉图。
   - **验证状态**：macOS 上 `dotnet test windows/tests/PastePlus.Tests` 与 `bash windows/scripts/check-on-mac.sh`（解决方案 + MediaChecks 编译）通过；Windows x64 打包及实机交互（含 `SetWindowRgn` 下菜单弹出、新建收藏夹遮罩与 OCR）记为待验收。
9. **晾衣架收藏夹拖拽与重开状态保留（macOS `v0.20.7` 同步，分支 `fix/windows-clothesline-sync`）**：
   - 新增 `ClotheslineDropPolicy.SessionTracker` 校验拖拽会话，为晾衣架内的 `FolderGridWindow` 接入卡片拖出、点击穿透/半透明（`LWA_ALPHA = 64`），并在隐藏、销毁、主题/语言重建及延迟回调时统一复位拖拽视觉、指针状态与点击穿透；拖放落点窗口查询排在恢复点击穿透与关闭收藏夹之前。
   - 晾衣架重开保留上次筛选标签、搜索词、选中项与横向滚动位置，收起态胶囊新增当前激活筛选标签胶囊；隐藏/粘贴导致历史重排后在后台刷新晾衣架并延迟恢复滚动位置；修复 `ResetToLatest` 与 `Escape` 清空搜索防抖竞态。
   - **验证状态**：macOS 上 `bash windows/scripts/check-on-mac.sh` 通过（`PastePlus.Tests` 385/385，`PastePlus.Windows.sln` + `PastePlus.MediaChecks` 0 错误、0 代码告警）；Windows x64 打包与实机验收（含 `glass` 主题 `DesktopAcrylicBackdrop` 下拖拽半透明、脱离窗口 `DropCompleted`、不接收拖放时的模拟粘贴回退以及重开滚动位置恢复）待完成。
10. **Windows 11 23H2（22631）启动崩溃修复（GitHub Issue #1，已合并 `main` 并发布 `windows-v0.14.4` / build 26）**：
    - `AppWindow.IsShownInSwitchers = false` 在 Windows 11 23H2（22631）等系统上抛出 `NotImplementedException`（`E_NOTIMPL` / `SetShownInSwitchers failed.`），导致启动或打开浮窗直接崩溃退出。
    - 在 `WindowHelper.HideFromSwitchers` 新增 Win32 降级实现（加上 `WS_EX_TOOLWINDOW`、移除 `WS_EX_APPWINDOW` 并调用 `SetWindowPos(..., SWP_FRAMECHANGED)`），在 `WindowChrome.HideFromSwitchers` 统一捕获异常并缓存降级状态，替换 `HistoryWindow` / `TrayWindow` / `FolderGridWindow` / `CaptureHost` / `PinWindow` / `RecordingWindow`（含倒计时窗）/ `ScrollingCaptureWindow`（含预览窗）共 9 处调用。
    - **验证状态**：macOS 上 `bash windows/scripts/check-on-mac.sh` 通过，已触发 GitHub Actions Windows x64 打包与冒烟测试；Windows 11 23H2（22631）实机启动/切窗验收待用户复测确认。
11. **自定义历史面板 7 标签栏与待办快捷键路由（分支 `feat/custom-history-tabs`，已合并 `main` 并发布 `windows-v0.15.0` / build 27）**：
    - 统一 7 项标签枚举 `HistoryTab`（`All` / `Favorites` / `Text` / `Link` / `Image` / `Todos` / `QrCodes`）与不可变配置 `HistoryTabSettings`（顺序、隐藏、至少保留一项、快捷键位映射与 `lastHistoryTab` 持久化）；卡片栏、晾衣架、跟随光标与托盘面板共用配置并跨窗同步 `lastHistoryTab`（750ms 防抖落盘 + 退出 flush）。
    - `HistoryWindow` 补齐 `TodoCard` / `QrCard` 与 macOS 统一（二维码卡片图片存在性检查移至后台线程预计算），移除旧版硬编码「文件」标签（文件记录仍可在「全部」「收藏」中查看）；`TrayWindow` 补齐「全部」「链接」标签、静默清空搜索防重复刷新，并支持 `Ctrl+1–7` / `Tab` 按可见顺序切换。
    - 「设置 › 通用 › 历史面板标签栏」提供实时胶囊预览、拖拽与上下按钮排序、显隐开关（最后一项禁关）、隐藏「待办」自动关闭提示与「在历史面板中打开待办」（`openTodoInHistoryPanel`）联动开关，「快捷键」页同步展示该开关与 `Tab / Ctrl+1–7` 提示。
    - **验证状态**：macOS 上 `bash windows/scripts/check-on-mac.sh` 通过（`PastePlus.Tests` 396/396，`PastePlus.Windows.sln` + `PastePlus.MediaChecks` 0 错误）；Windows x64 打包及实机验收（含设置页拖拽排序、卡片栏/晾衣架内待办与二维码卡片交互及 `openTodoInHistoryPanel` 快捷键路由）待完成。

界面规格（字号、间距、圆角、配色、动效、交互、文案和取舍原则）整理在 [DESIGN.md](DESIGN.md)，数值来自 mac Swift 源码；
两者不一致时以 mac 源码为准并修正 DESIGN.md。文末有 Swift ↔ C# 文件对照。

### UI 待打磨

做功能时注意到、但这次没处理的界面细节记在这里（哪个界面、哪里不满意、可能的做法），留给 UI 审查统一处理。处理完就删掉。

- 全部 6 套主题（`ink` / `paper` / `blueprint` / `glass` / `pixel` / `brutalism`，含流光玻璃 `DesktopAcrylicBackdrop` + 不透明度滑块、像素硬偏移阴影与直角、粗野主义无阴影高对比）及收藏夹界面（`FolderGridWindow`、`GroupCard`、`GroupEditorView`、`TrayWindow` 收藏夹网格）：当前仅完成 macOS 上单测与编译检查，尚未在 Windows 真机或 CI 截图（`ui-snapshots.ps1`）中核对各主题的视觉层次、字体行高、网格内边距、晾衣架错开纸片层次及 `FolderGridWindow` 弹出定位。
- 晾衣架收起胶囊中的当前筛选标签胶囊对齐，以及 `glass` 主题（`DesktopAcrylicBackdrop`）下 `FolderGridWindow` 拖拽半透明（`LWA_ALPHA = 64`）效果：需在 Windows 真机或 CI 截图中核对视觉表现。

---

## 3. 踩过的坑

### WinUI 3（纯代码、无 XAML、unpackaged）

| 现象 | 原因与做法 |
| :--- | :--- |
| 一启动就崩，事件查看器：`Microsoft.UI.Xaml.dll`，`0xc000027b` | 没有 App.xaml 时 XAML 编译器不生成类型元数据。`App` 必须实现 `IXamlMetadataProvider`，转给 `XamlControlsXamlMetaDataProvider`（见 `App.cs`） |
| 发布版一启动就崩：`Cannot locate resource from 'ms-appx:///Microsoft.UI.Xaml/Themes/themeresources.xaml'` | 没有 .xaml 文件时 `dotnet publish` 不复制本项目的 `PastePlus.pri`。csproj 里的 `PublishProjectPri` 目标负责补上 |
| Native AOT 下 `(Style)Application.Current.Resources[...]` 抛 `InvalidCastException` | 原生创建的对象在 AOT 下只投影成 `DependencyObject`。用 `.As<T>()`（`WindowChrome.Style`）；托管代码自己 `new` 出来的对象强转没问题 |
| WinAppSDK 2.6.4 里没有 `TitleBarTheme` | 标题栏深浅色用 DWM `DWMWA_USE_IMMERSIVE_DARK_MODE`（`WindowHelper.UseDarkTitleBar`），并在 `ActualThemeChanged` 时同步 |
| 设定的窗口高度放不下内容，底边被裁 | 系统边框会占客户区。按 `AppWindow.Size - AppWindow.ClientSize` 补足（`HistoryWindow.PlaceOnCursorDisplay`） |
| 发布目录 195 MB | 元包 `Microsoft.WindowsAppSDK` 会带进 AI / ML / Search / Widgets。只引用 `Microsoft.WindowsAppSDK.WinUI`；`CopyOutputSymbolsToPublishDirectory=false` 去掉 PDB |
| macOS 上编译检查报“需要引用 Microsoft.WindowsAppSDK.Runtime” | 非 Windows 上 `WindowsAppSDKSelfContained=false`，csproj 里只在非 Windows 条件下引用 Runtime 包，不影响 Windows 发布 |
| 透明背景画成黑色、创建系统 Compositor 失败 | WinUI 的队列是 `Microsoft.UI.Dispatching`，还需创建并保留 `Windows.System.DispatcherQueue`；透明画刷配合屏幕外空区域的 DWM blur-behind 才能逐像素合成 |
| 图片拖放在 `SetStorageItems` 抛 `Failed to create a CCW` | 集合表达式、显式数组和 `List<IStorageItem>` 在当前配置下都无法封送；本阶段直接用 `SetBitmap(RandomAccessStreamReference.CreateFromFile(file))` 提供位图，不附带文件列表 |
| `DisplayArea.FindAll().Select(...)` 枚举抛 `InvalidCastException` | 当前 WinRT 集合枚举投影不可用，用 `Count` 和索引读取显示器，不经 LINQ 枚举原生集合 |
| `FileSavePicker.FileTypeChoices.Add` 在 AOT 下无法为 `List<string>` 创建 CCW | 截图第一阶段直接写系统下载目录，文件名包含时间和 UUID，并用 `CreateNew` 防止覆盖 |
| 从隐藏托盘打开后粘贴目标变成系统托盘 | Windows 11 隐藏图标窗口类名为 `TopLevelWindowForOverflowXamlIsland`，与旧 `NotifyIconOverflowWindow` 一起排除，沿用之前激活的外部应用 |
| 按 Esc 取消拖放后反而模拟粘贴 | 系统拖放循环会消费 `GetAsyncKeyState` 的低位；只在拖拽期间装低级键盘钩子记录 Esc，结束即卸载；面板的 Esc 快捷键在拖拽期间也不执行关闭 |
| 0.9.2 双击即弹「启动失败：Index was outside the bounds of the array」 | 筛选列表加了一项，平行的颜色数组没跟着加（`HistoryWindow.BuildFilters`）。这类只在界面创建时才会触发的错误，macOS 上编译和单元测试都发现不了；x64 workflow 的冒烟测试会安装并启动一次，看 20 秒后进程是否还在、日志有无 `[ERROR]` |
| Velopack `Setup.exe --installto` 指向非空目录时，把整个目录改名后替换 | 安装程序只交出空目录、不存在的目录或已有的 PastePlus 安装目录；选中整个盘或有其他文件的文件夹时在里面建 `PastePlus` 子文件夹（`FolderLocations.Resolve`） |
| 晾衣架等透明窗口底色不透明（白 / 黑），阴影在窗口区域边缘被截断 | 只用 DWM blur-behind 在部分机器上无效。第一次显示前加 `WS_EX_LAYERED`、**不要**调用 `SetLayeredWindowAttributes`，再配透明 SystemBackdrop（`FloatingWindow.Prepare`） |
| 阴影在元素边缘被生硬切断 / 出现深色矩形 | 把 `RoundedShadow` 的 LayerVisual 放大到元素外会把整块范围画成深色矩形，不要这样做；透明分层窗口里合成阴影也会画成深色块，那类窗口（晾衣架）不加阴影 |
| 晾衣架格子被移除后仍可能收到入场 / 指针回调 | 入场计时器用 `UiTimer` 并退订，移除前停止 Composition 动画，后续指针回调不再启动动画；筛选刷新重建格子，同查询重开才复用整排。连续 Tab 的用户闪退仍待 Windows 回归确认 |
| 无边框 WinUI 窗口客户区比窗口小 6px，全屏遮罩里的冻结画面错位、边缘一圈白框 | OverlappedPresenter 保留 3px `WS_DLGFRAME`，改样式会被改回。全屏遮罩把窗口外扩让客户区盖住屏幕；小浮窗用窗口区域裁掉细框 |
| 1080p 截图贴图后文字比屏幕略糊，PNG 尺寸却正确 | 原始尺寸贴图仍按工作区缩小；全屏选区 + 默认留白 + 任务栏会让 100% 变成约 91.49%。截图贴图初始始终保留原始像素，超出的部分允许拖动；历史预览才自动适配工作区。图片直接用 `Image` 填充目标像素矩形，避免在原始像素与有效像素之间再套 `Viewbox` |
| 录出的 MP4 上下颠倒 | Media Foundation 把未压缩 RGB 帧当作自下而上。输入类型设正的 `MF_MT_DEFAULT_STRIDE`（宽 × 4）声明自上而下，不用再翻转像素（`MediaWriter`），MediaChecks 有方向检查 |
| 连续截图后私有内存一直涨（每次约 1.5 MB，闲置不回落） | WinUI 每新建、关闭一个窗口都会留下一些原生内存。截图遮罩改成每块屏幕一个隐藏复用的宿主窗口（`CaptureHost`），截图状态仍每次新建；宿主按屏幕位置和 DPI 配对复用，不让隐藏窗口换到缩放不同的屏幕 |
| CI 截图里看不到录屏浮条、倒计时和选区框 | 它们设置了 `WDA_EXCLUDEFROMCAPTURE`，截屏同样截不到；CI 设置 `PASTEPLUS_CAPTURE_VISIBLE=1` 跳过排除 |
| PowerShell 7 的 `Start-Process -Wait` 一直不返回 | 它会等整个进程树，Velopack 装完启动的 PastePlus 不会退出。用 `-PassThru` 再 `WaitForExit(毫秒)` |
| Windows 11 23H2（22631）等系统启动即崩：`AppWindow.IsShownInSwitchers` 抛 `NotImplementedException`（`SetShownInSwitchers failed.`） | WinAppSDK 2.6.4 的 `AppWindow.IsShownInSwitchers` 在旧版 Windows 上可能返回 `E_NOTIMPL`。统一收口到 `WindowChrome.HideFromSwitchers`：首次失败捕获异常并缓存降级标记，回退到 Win32 `WindowHelper.HideFromSwitchers`（加 `WS_EX_TOOLWINDOW`、去 `WS_EX_APPWINDOW` 并 `SWP_FRAMECHANGED`） |

### Win32 / 系统行为

| 现象 | 原因与做法 |
| :--- | :--- |
| 截图遮罩盖住全屏时，UIA `ElementFromPoint` 只能取到遮罩自己 | 按坐标找元素的 API 都先走 `WindowFromPoint`。改为用截图前的窗口快照找目标 HWND，再 `ElementFromHandleBuildCache` + `FindAllBuildCache`（CacheRequest 批量取 BoundingRectangle / ControlType / IsOffscreen，一个容器一次往返），结果写进会话空间缓存 `CaptureSpatialIndex`；UIA 拿不到树时退回 `AccessibleObjectFromWindow` + `accHitTest`（`CaptureElementDetector`）。跨进程调用放在 3 条按进程分派的 MTA 后台线程，UIA 连接 / 事务超时 150ms，MSAA 单次调用超 150ms 用 `CoCancelCall`，整次超 1.2s 丢弃线程并临时跳过该进程。CsWin32 `allowMarshaling:false` 生成的 UIA 结构体指针不经封送，AOT 安全；用到的方法要写进 `NativeMethods.json` 的 `preserveSigMethods` |
| 开机自启后、或设置窗口开着时，快捷键呼出的面板拿不到键盘焦点，输入落在原窗口 | 前台锁拒绝激活。`WindowHelper.BringToForeground`：失败时临时 `AttachThreadInput` 到前台线程再 `SetForegroundWindow` |
| 托盘气泡通知完全看不到 | 勿扰 / 专注模式下旧式 `NIF_INFO` 气泡直接被丢弃。改用 `AppNotificationManager`：**必须先订阅 `NotificationInvoked` 再 `Register`**；卸载钩子里 `UnregisterAll` |
| 全新系统上更新签名校验失败（`libsodium` 加载不了） | NSec 的 libsodium.dll 依赖 VC++ 运行库。已换成纯托管的 BouncyCastle（密钥格式不变，有 RFC 8032 测试向量） |
| 开机自启开关在 Debug 版和发布版显示不一致 | 判断依据是 Run 项里的 exe 路径。测试时两个 exe 混用会残留 Run 项，注意清理 `HKCU\Software\Microsoft\Windows\CurrentVersion\Run\PastePlus` |
| CsWin32 生成的 `IDXGIOutputDuplication.AcquireNextFrame` 一超时就抛异常 | `allowMarshaling:false` 下返回 HRESULT 的方法默认失败即抛。需要自己判断返回值的方法写进 `NativeMethods.json` 的 `comInterop.preserveSigMethods` |
| 桌面复制在 CI runner、远程桌面、UAC 安全桌面或显卡重置时不可用 / 中途失效（`ACCESS_LOST`） | 先用 GDI 抓第一帧（桌面复制在画面变化前拿不到帧）；创建失败或连续失败几次，本次录屏整段改用 GDI（`ScreenGrabber`），录制不中断 |
| 硬件 H.264 编码器能创建，写第一帧时失败 | 部分显卡驱动 / 没有显卡的机器上会这样。第一帧失败就关掉写入器，改用软件编码器重建（`ScreenRecorder`） |
| 录屏声音比画面早 / 晚几百毫秒 | 音频时间轴的起点要和画面时钟同一刻定下：打开声卡、编码器都要时间，起点早于画面时钟就会整段错位。`_audioOrigin` 在画面时钟启动时才设，之前到达的音频包丢掉 |
| 低级键盘 / 鼠标钩子线程偶发 `ObjectDisposedException` | 钩子线程启动慢时会晚于 `Dispose` 才 `Set` 就绪信号。`ManualResetEventSlim` 不释放（`InputMonitor`、`AudioCapture`） |
| 读 GIF 像素颜色通道错位 | `BitmapDecoder.GetPixelDataAsync()` 不指定格式时 GIF 返回 RGBA。读像素时显式要 `BitmapPixelFormat.Bgra8`（MediaChecks） |

### 工程约定

- 部分 .cs 文件带 UTF-8 BOM，部分不带：用脚本改文件时保持原样，不要统一加或去。
- ARM64 机器上编译运行加 `-p:Platform=ARM64`（csproj 会据此选 `win-arm64`）。
- Native AOT 需要 VS Build Tools 的 C++ 工具（ARM64 要勾 ARM64 生成工具）。

---
