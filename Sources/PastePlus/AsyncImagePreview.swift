import AppKit
import SwiftUI

/// 视图只展示已加载结果，图片读取和解码复用共享后台加载器。
struct AsyncImagePreview<Content: View>: View {
    let path: String?
    var maxPixelSize: Int = 512
    var isActive = true
    @ViewBuilder var content: (NSImage?, Bool) -> Content

    @Environment(\.isPanelVisible) private var isPanelVisible
    @State private var loadedPreview: LoadedPreview?

    /// 请求身份同时约束任务重启和结果展示，切换路径时不会短暂显示旧图。
    private struct Request: Equatable {
        let path: String?
        let maxPixelSize: Int
        let isActive: Bool
    }

    private struct LoadedPreview {
        let request: Request
        let image: NSImage?
    }

    var body: some View {
        let request = Request(
            path: path,
            maxPixelSize: max(32, maxPixelSize),
            isActive: isActive && isPanelVisible
        )
        let current = request.isActive && loadedPreview?.request == request ? loadedPreview : nil
        // 异步结果还没回来时先看内存缓存：命中就直接显示，
        // 列表滚动导致视图被回收重建时不会出现占位闪烁。
        let cached: NSImage? = (current == nil && request.isActive)
            ? request.path.flatMap { ImagePreviewCache.cachedPreview(at: $0, maxPixelSize: request.maxPixelSize) }
            : nil
        content(current?.image ?? cached, current != nil || cached != nil)
            .task(id: request) {
                guard !Task.isCancelled else { return }
                loadedPreview = nil
                guard request.isActive else { return }
                let image: NSImage?
                if let path = request.path {
                    if let cached = ImagePreviewCache.cachedPreview(at: path, maxPixelSize: request.maxPixelSize) {
                        image = cached
                    } else {
                        image = await ImagePreviewCache.loadPreview(at: path, maxPixelSize: request.maxPixelSize)
                    }
                } else {
                    image = nil
                }
                guard !Task.isCancelled else { return }
                loadedPreview = LoadedPreview(request: request, image: image)
            }
            .onDisappear { loadedPreview = nil }
    }
}
