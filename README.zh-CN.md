<div align="center">
  <img src="Resources/AppIconSource.png" alt="PastePlus 图标" width="96" height="96" />
  <h1>PastePlus</h1>
  <p>
    <strong>双端原生剪贴板历史、像素级截图标注与长截图、自动运镜区域录屏、屏幕钉图、拼图与本地待办 / 二维码工作台。</strong><br />
    macOS 原生 <strong>Swift 6</strong> + Windows 原生 <strong>C# / WinUI 3 Native AOT</strong>。零 Electron，100% 本地存储。
  </p>
  <p>
    <a href="README.md">English</a> | <strong>简体中文</strong>
  </p>
  <p>
    <a href="https://github.com/k7airos/PastePlus/releases"><img src="https://img.shields.io/badge/macOS-14%2B%20Apple%20Silicon-111827?logo=apple&logoColor=white" alt="macOS 14+ Apple Silicon" /></a>
    <a href="https://github.com/k7airos/PastePlus/releases"><img src="https://img.shields.io/badge/Windows-10%2F11%20x64-0078D4?logo=windows&logoColor=white" alt="Windows 10/11 x64" /></a>
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPLv3%20%2B%20Commercial-blue" alt="GPLv3 + 商业双授权" /></a>
    <a href="https://pasteplus.akang.store"><img src="https://img.shields.io/badge/%E4%BA%A4%E4%BA%92%E5%AE%98%E7%BD%91-pasteplus.akang.store-750EE4" alt="交互官网" /></a>
  </p>
</div>

---

<p align="center">
  <img src="docs/assets/preview-clothesline-hero.png" alt="PastePlus 流光玻璃主题晾衣架模式与自定义面板背景图" width="100%" /><br />
  <sub><strong>流光玻璃 + 晾衣架模式</strong> · 透明底可拖拽卡片，自定义面板背景图仅透出在卡片内</sub>
</p>

> **在线交互预览**：无需安装，直接在浏览器体验界面与交互 **[pasteplus.akang.store](https://pasteplus.akang.store)**。中文使用文档见 [`docs/user-guide/`](docs/user-guide/)。

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/assets/preview-history.png" alt="标准卡片栏与屏幕钉图" width="100%" /><br />
      <sub><strong>标准卡片栏 &amp; 屏幕钉图</strong> · 底部/顶部历史卡片栏、文件/色卡预览与置顶钉图</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/assets/preview-capture.png" alt="截图标注与共享序号" width="100%" /><br />
      <sub><strong>截图标注 &amp; 长截图</strong> · 弧形箭头、跨工具共享序号与滚动拼接</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="docs/assets/preview-recording.png" alt="自动运镜区域录屏" width="100%" /><br />
      <sub><strong>自动运镜区域录屏</strong> · MP4/GIF、系统声音 + 麦克风混轨、点击与按键显示</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/assets/preview-themes.png" alt="流光玻璃、7 套主题与自定义背景图" width="100%" /><br />
      <sub><strong>流光玻璃、7 套主题 &amp; 自定义背景图</strong> · 不透明度实时调节、晾衣架切片预览与暗夜墨色</sub>
    </td>
  </tr>
</table>

## 下载与安装

| 平台 | 最新版本 | 直接下载 | 包管理器 |
| --- | --- | --- | --- |
| **macOS**（14+ Apple Silicon） | `v0.21.0` | [GitHub Releases（.dmg / .tar.xz）](https://github.com/k7airos/PastePlus/releases/latest) · [官网](https://pasteplus.akang.store) | `brew tap k7airos/tap && brew trust k7airos/tap && brew install --cask pasteplus` |
| **Windows**（10/11 x64） | `v0.15.0` | [GitHub Releases（Setup.exe / Portable.zip）](https://github.com/k7airos/PastePlus/releases) · [官网](https://pasteplus.akang.store) | `winget install k7airos.PastePlus` *（公开同步上线）* |

- **macOS**：官方包使用 Developer ID 签名并通过 Apple 公证。首次启动请按提示授予**辅助功能**（自动粘贴、按键显示）和**屏幕录制**（截图、长截图、录屏）权限。
- **Windows**：独立自包含 WinUI 3 Native AOT 构建，无需额外安装 .NET 运行库或 Electron，支持自定义程序/数据目录与便携包。

## 核心特性与双端对齐

| 模块 | 核心能力 | macOS（`v0.21.0`） | Windows（`v0.15.0`） |
| --- | --- | :---: | :---: |
| **剪贴板历史** | 文本、链接、颜色、图片、文件（仅存路径不读文件正文）、内容与来源应用模糊搜索 | ✅ | ✅ |
| **三种面板形态** | 透明底可拖拽**晾衣架**、**标准卡片栏**、指针旁**跟随光标**多标签快选 | ✅ | ✅ |
| **收藏夹与收集** | 8 色收藏夹、开启**收集模式**自动归档新复制记录、多选批量收藏/删除 | ✅ | ✅ |
| **截图与长截图** | 窗口吸附、弧形箭头、实/虚/波浪画笔、跨工具共享序号、马赛克、圆角/留白/阴影、撤销重做、**滚动长截图拼接** | ✅ | ✅ |
| **OCR 与翻译** | 系统本地 OCR + 可选自定义 OpenAI 兼容 HTTPS 翻译（需主动点击才发送） | ✅ | ✅ |
| **区域录屏** | MP4 / GIF、系统声音 + 麦克风混轨、光标/点击/按键显示、**自动运镜**（镜头幅度与灵敏度可调） | ✅ | ✅ |
| **钉图与拼图** | 截图/图片/文字卡片置顶钉图（滚轮缩放）；10 种布局拼图（1x–3x 导出） | ✅ | ✅ |
| **待办与二维码** | 本地待办分类/优先级/到期日、二维码生成与识别 | ✅ | ✅ |
| **快速操作** | 全局快捷键直接粘贴、钉图或下载指定分类第 1–5 条记录 | ✅ | ✅ |
| **多主题与双语** | 默认跟随系统（中/英即时切换）、多套原生主题与表面不透明度 | 7 套主题（流光玻璃、绯樱和纸等）+ 自定义背景图 | 6 套主题 + 不透明度滑块 |

### 默认快捷键

| 功能 | macOS | Windows |
| --- | --- | --- |
| 历史面板 | `⌥⌘V` | `Ctrl+Alt+V` |
| 区域截图 | `⌥⌘S` | `Ctrl+Alt+S` |
| 待办与二维码 | `⌥⌘T` | `Ctrl+Alt+T` |
| 拼图窗口 | `⌥⌘P` | `Ctrl+Alt+P` |
| OCR 识别 | — | `Ctrl+Alt+O` |
| 面板内钉图 / 收藏 | `⌘P` / `⌘D` | `Ctrl+P` / `Ctrl+D` |

所有全局与面板快捷键均可在设置中自定义。

## 从源码构建

### macOS（macOS 14+，Xcode 16+ / Swift 6）

```bash
# 运行核心行为测试
swift run PastePlusCoreBehaviorTests

# 编译调试版可执行文件
swift build --product PastePlus

# 构建无证书本地可运行的 .app（社区开发者模式，自动关闭官方更新源）
Scripts/build-app.sh --adhoc

# 或使用钥匙串自建代码签名证书（重编后可保留辅助功能与录屏权限，自动关闭官方更新源）
Scripts/build-app.sh --self-signed "你的本地证书名"

open dist/PastePlus.app
```

### Windows（Windows 10 19041+ / Windows 11，.NET 10 SDK）

```powershell
cd windows
dotnet test tests\PastePlus.Tests
dotnet run --project src\PastePlus.App
```

在 macOS 上也可以运行全部 Windows 单元测试并对整个 Windows 解决方案做编译检查：

```bash
bash windows/scripts/check-on-mac.sh
```

更多 Windows 架构与 Native AOT 构建细节见 [windows/README.md](windows/README.md)。

## 赞助支持、交流群与商业授权

PastePlus 由独立开发者 **Kairos** 长期维护，源码与 GitHub Releases 遵循 GPLv3 永久免费开源。如果它提升了你的日常效率，欢迎点个 Star、进群交流，或请作者喝杯咖啡。

<div align="center">
  <table>
    <thead>
      <tr>
        <th align="center" width="360">☕ 赞助支持</th>
        <th align="center" width="360">💬 微信交流群</th>
      </tr>
    </thead>
    <tbody>
      <tr>
        <td align="center" valign="top" width="360">
          <img src="docs/assets/wechat-sponsor-qr.jpg" alt="微信赞赏码：给阿康赞赏" height="260" /><br />
          <sub><strong>微信赞赏码</strong> · 扫码请阿康喝杯咖啡</sub><br /><br />
          <a href="https://ifdian.net/a/k7airos"><img src="https://img.shields.io/badge/%E7%88%B1%E5%8F%91%E7%94%B5-%E5%BE%AE%E4%BF%A1%20%2F%20%E6%94%AF%E4%BB%98%E5%AE%9D-946CE6" alt="爱发电赞助（微信 / 支付宝）" /></a>
        </td>
        <td align="center" valign="top" width="360">
          <img src="docs/assets/wechat-group-qr.png" alt="微信交流群二维码：PastePlus@早早集市" height="260" /><br />
          <sub><strong>PastePlus@早早集市</strong> · 反馈 · 交流 · 更新通知</sub><br /><br />
          <a href="https://github.com/k7airos/PastePlus/issues"><img src="https://img.shields.io/badge/%E4%BA%8C%E7%BB%B4%E7%A0%81%E8%BF%87%E6%9C%9F%3F-GitHub%20Issues-111827" alt="二维码过期？提交 Issue" /></a>
        </td>
      </tr>
    </tbody>
  </table>
</div>

> **商业双授权 & 原生桌面定制**：如果你的团队需要 **商业闭源授权**（绕开 GPLv3 开源传染要求用于商业产品/商店分发），或有 **macOS（Swift）/ Windows（C# WinUI 3）原生桌面应用定制开发**需求，欢迎发邮件联系 **`ancient1@agent.qq.com`**。

<p align="center">
  <a href="https://pasteplus.akang.store"><img src="https://img.shields.io/badge/%E4%BA%A4%E4%BA%92%E5%AE%98%E7%BD%91-pasteplus.akang.store-750EE4" alt="交互官网" /></a>
  <a href="https://akang.store"><img src="https://img.shields.io/badge/%E6%9B%B4%E5%A4%9A%E4%BD%9C%E5%93%81-akang.store-111827" alt="早早集市" /></a>
  <a href="mailto:ancient1@agent.qq.com"><img src="https://img.shields.io/badge/%E5%95%86%E5%8A%A1%E5%90%88%E4%BD%9C-ancient1%40agent.qq.com-0078D4" alt="商务合作邮箱" /></a>
</p>

---

## 开源协议与商标声明

- 代码采用 **GNU General Public License v3.0**，并附带 **Microsoft Windows App SDK & WebView2 §7 链接/打包例外条款**，详见 [`LICENSE`](LICENSE) 与 [`LICENSE-EXCEPTION.md`](LICENSE-EXCEPTION.md)。
- `PastePlus` 名称、官方图标、Bundle ID（`local.pasteplus`）及官方更新源受 GPLv3 §7(e) 商标条款保留，详见 [`TRADEMARK.md`](TRADEMARK.md)。
- 第三方依赖许可清单见 [`THIRD-PARTY-NOTICES.md`](THIRD-PARTY-NOTICES.md)。
- 提交外部 PR 需同意贡献者许可协议（CLA），详见 [`CONTRIBUTING.md`](CONTRIBUTING.md)。
