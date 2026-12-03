// 运行：swiftc -swift-version 6 -parse-as-library Sources/PastePlus/ImagePreviewCache.swift Sources/PastePlus/PanelVisibility.swift Sources/PastePlus/AsyncImagePreview.swift Scripts/check-history-preview.swift -o /tmp/pasteplus-preview-check
// 然后执行 /tmp/pasteplus-preview-check；仅使用临时图片，不读取用户历史。
import AppKit
import Foundation
import ImageIO
import SwiftUI

@main
struct HistoryPreviewCheck {
    @MainActor
    static func main() {
        // SwiftUI 的视图任务需要真实 AppKit 主事件循环。
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                try await runChecks()
                print("HistoryPreviewCheck passed")
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("HistoryPreviewCheck failed: \(error)\n".utf8))
                exit(1)
            }
        }
        application.run()
    }

    @MainActor
    private static func runChecks() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PastePlus-preview-check-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let paths = try makeImages(in: directory)

        // 先量出旧同步路径的阻塞时间，再用同一组冷缓存图片验证主线程可响应。
        let baselineStart = ContinuousClock.now
        for path in paths {
            try check(ImagePreviewCache.preview(at: path) != nil, "同步基线图片读取失败")
        }
        print("同步读取 8 张 40MP 图片：\(baselineStart.duration(to: .now))")

        for limit in [320, 512, 768] {
            ImagePreviewCache.clear()
            var ticks = 0
            var maximumGap = Duration.zero
            let heartbeat = Task { @MainActor in
                var previous = ContinuousClock.now
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(5)) } catch { return }
                    let now = ContinuousClock.now
                    maximumGap = max(maximumGap, previous.duration(to: now))
                    previous = now
                    ticks += 1
                }
            }
            defer { heartbeat.cancel() }
            await Task.yield()
            for path in paths {
                let image = await ImagePreviewCache.loadPreview(at: path, maxPixelSize: limit)
                try check(image?.size == NSSize(width: limit, height: limit * 5 / 8), "预览尺寸错误：\(limit)")
            }
            heartbeat.cancel()
            await heartbeat.value
            try check(ticks > 5, "图片解码阻塞了主线程")
            try check(maximumGap < .milliseconds(250), "主线程出现明显停顿：\(maximumGap)")
            print("冷缓存 \(limit) 像素：主线程响应 \(ticks) 次，最大间隔 \(maximumGap)")
        }

        let cached = await ImagePreviewCache.loadPreview(at: paths[0])
        let reused = await ImagePreviewCache.loadPreview(at: paths[0])
        try check(cached === reused, "重复读取未复用缓存")
        let missing = await ImagePreviewCache.loadPreview(at: directory.appendingPathComponent("missing.png").path)
        try check(missing == nil, "缺失图片应返回 nil")
        // 已取消的离屏请求即使命中缓存也不应继续加载。
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await ImagePreviewCache.loadPreview(at: paths[0])
        }
        let cancelledImage = await cancelled.value
        try check(cancelledImage == nil, "已取消请求仍返回图片")
        try await checkViewLifecycle(paths: paths, directory: directory)
    }

    /// 用真实视图生命周期检查重绘、过期请求和隐藏后的资源释放。
    @MainActor
    private static func checkViewLifecycle(paths: [String], directory: URL) async throws {
        ImagePreviewCache.clear()
        let model = PreviewProbeModel(path: paths[0])
        let observation = PreviewObservation()
        let visibility = PanelVisibilityState()
        visibility.isVisible = true
        let host = NSHostingView(rootView: PanelVisibilityHost(
            visibility: visibility,
            content: PreviewProbeView(model: model, observation: observation)
        ))
        let window = NSWindow(
            contentRect: NSRect(x: -2_000, y: -2_000, width: 100, height: 100),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        try await waitUntil("首次预览未加载") { observation.hasLoaded && observation.image != nil }
        weak var firstImage = observation.image
        let firstIdentity = observation.image.map(ObjectIdentifier.init)

        // 删除源图并清缓存后，普通父视图刷新仍应保留已加载的同一个结果。
        ImagePreviewCache.clear()
        try FileManager.default.removeItem(atPath: paths[0])
        for revision in 1...3 {
            model.revision = revision
            try await waitUntil("父视图没有刷新") { observation.revision == revision }
            try check(observation.image.map(ObjectIdentifier.init) == firstIdentity, "父视图刷新重新取图或清空了预览")
        }
        visibility.isVisible = false
        window.orderOut(nil)
        try await waitUntil("隐藏后预览未释放") { observation.image == nil && firstImage == nil }

        // 隐藏时换到新路径，随后删除文件；重显必须失败，不能读到隐藏期间生成的缓存。
        let hiddenPath = directory.appendingPathComponent("hidden.png").path
        try FileManager.default.copyItem(atPath: paths[1], toPath: hiddenPath)
        model.path = hiddenPath
        try await waitUntil("隐藏路径未更新") { observation.path == hiddenPath }
        try await Task.sleep(for: .milliseconds(150))
        try FileManager.default.removeItem(atPath: hiddenPath)
        visibility.isVisible = true
        window.orderFront(nil)
        try await waitUntil("缺失图片请求未结束") { observation.hasLoaded }
        try check(observation.image == nil, "隐藏窗口仍加载了图片")

        visibility.isVisible = false
        try await waitUntil("窗口隐藏状态未传播") { !observation.hasLoaded }
        try FileManager.default.copyItem(atPath: paths[1], toPath: hiddenPath)
        visibility.isVisible = true
        try await waitUntil("重新显示未恢复预览") { observation.hasLoaded && observation.image != nil }

        let portraitPath = directory.appendingPathComponent("portrait.png").path
        try makeImage(at: URL(fileURLWithPath: portraitPath), width: 80, height: 160)
        model.path = paths[2]
        try await waitUntil("路径切换未进入加载态") { observation.path == paths[2] && !observation.hasLoaded }
        try check(observation.image == nil, "新路径展示了旧图片")
        model.path = portraitPath
        try await waitUntil("最新路径未加载完成") { observation.path == portraitPath && observation.hasLoaded }
        try check(observation.image?.size == NSSize(width: 80, height: 160), "快速切换路径后发生串图")
        // 等待串行加载器排空，再确认被取消的大图没有覆盖最新结果。
        _ = await ImagePreviewCache.loadPreview(at: portraitPath, maxPixelSize: 320)
        try await Task.sleep(for: .milliseconds(50))
        try check(observation.image?.size == NSSize(width: 80, height: 160), "过期请求回填了图片")

        weak var disappearingImage = observation.image
        ImagePreviewCache.clear()
        model.isMounted = false
        try await waitUntil("离屏后预览未释放") { disappearingImage == nil }
        model.isMounted = true
        try await waitUntil("重新挂载未恢复加载") { observation.hasLoaded && observation.image != nil }
        print("NSHostingView：父视图重绘、路径切换、隐藏暂停/释放、缺失文件及重显检查通过")
    }

    @MainActor
    private static func waitUntil(_ message: String, condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition() {
            try check(ContinuousClock.now < deadline, message)
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        if !condition {
            throw NSError(domain: "HistoryPreviewCheck", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    /// 使用默认允许的 40MP 图片，复现长时间使用后缩略图缓存失效。
    private static func makeImages(in directory: URL) throws -> [String] {
        let original = directory.appendingPathComponent("original.png")
        try makeImage(at: original, width: 8_000, height: 5_000)
        return try (0..<8).map { index in
            let url = directory.appendingPathComponent("\(index).png")
            try FileManager.default.copyItem(at: original, to: url)
            return url.path
        }
    }

    private static func makeImage(at url: URL, width: Int, height: Int) throws {
        try autoreleasepool {
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            context.setFillColor(CGColor(red: 0.3, green: 0.5, blue: 0.7, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
            CGImageDestinationAddImage(destination, context.makeImage()!, nil)
            try check(CGImageDestinationFinalize(destination), "临时图片写入失败")
        }
    }
}

@MainActor
private final class PreviewProbeModel: ObservableObject {
    @Published var path: String
    @Published var revision = 0
    @Published var isMounted = true

    init(path: String) { self.path = path }
}

/// 只弱引用预览图片，避免检查器本身影响资源释放结果。
@MainActor
private final class PreviewObservation {
    weak var image: NSImage?
    var hasLoaded = false
    var path = ""
    var revision = -1
}

private struct PreviewProbeView: View {
    @ObservedObject var model: PreviewProbeModel
    let observation: PreviewObservation

    var body: some View {
        if model.isMounted {
            AsyncImagePreview(path: model.path, maxPixelSize: 320) { image, hasLoaded in
                PreviewRecorder(
                    image: image, hasLoaded: hasLoaded, path: model.path,
                    revision: model.revision, observation: observation
                )
            }
        }
    }
}

private struct PreviewRecorder: NSViewRepresentable {
    let image: NSImage?
    let hasLoaded: Bool
    let path: String
    let revision: Int
    let observation: PreviewObservation

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ nsView: NSView, context: Context) {
        observation.image = image
        observation.hasLoaded = hasLoaded
        observation.path = path
        observation.revision = revision
    }
}
