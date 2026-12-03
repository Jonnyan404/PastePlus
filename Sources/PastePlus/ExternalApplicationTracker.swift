import AppKit

@MainActor
final class ExternalApplicationTracker {
    private(set) var lastApplication: NSRunningApplication?
    private var observer: NSObjectProtocol?

    init() {
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey]
                    as? NSRunningApplication,
                  application.bundleIdentifier != Bundle.main.bundleIdentifier,
                  !application.isTerminated else {
                return
            }
            MainActor.assumeIsolated {
                self?.lastApplication = application
            }
        }
    }

    /// 最近一次到前台的外部应用，已退出则为空。
    var recentApplication: NSRunningApplication? {
        lastApplication?.isTerminated == false ? lastApplication : nil
    }

    func currentExternalApplication() -> NSRunningApplication? {
        guard let frontmost = NSWorkspace.shared.frontmostApplication,
              frontmost.bundleIdentifier != Bundle.main.bundleIdentifier,
              !frontmost.isTerminated else {
            return lastApplication?.isTerminated == false ? lastApplication : nil
        }
        lastApplication = frontmost
        return frontmost
    }
}
