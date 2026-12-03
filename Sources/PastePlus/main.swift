import AppKit

let app = NSApplication.shared
#if PASTEPLUS_DEBUG_TOOLS
// 调试版：先确定数据目录（AppState 初始化时就会读取路径），失败则直接退出，绝不回落到正式数据。
guard let debugTools = DebugToolsSession.bootstrap() else {
    exit(1)
}
let delegate = AppDelegate(debugTools: debugTools)
#else
let delegate = AppDelegate()
#endif
app.delegate = delegate
app.run()
