import AppKit
import PastePlusCore
import UserNotifications

/// 统一管理应用内系统通知的发送、代理与点击路由。
///
/// `UNUserNotificationCenter.current()` 在非 `.app` bundle 环境（如直接运行 `swift run`）
/// 下会触发 Objective-C 异常崩溃，因此所有访问均受 `isSupportedAppBundle` 保护。
@MainActor
final class AppNotificationCenter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = AppNotificationCenter()

    static var isSupportedAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    nonisolated static let actionKey = "action"
    nonisolated static let revealDirectoryAction = "revealDirectory"
    nonisolated static let directoryPathKey = "path"
    nonisolated static let markdownPathKey = "markdownPath"

    private var onOpenUpdate: (@MainActor () -> Void)?

    private override init() {
        super.init()
    }

    func configure(onOpenUpdate: @escaping @MainActor () -> Void) {
        self.onOpenUpdate = onOpenUpdate
        guard Self.isSupportedAppBundle else { return }
        UNUserNotificationCenter.current().delegate = self
    }

    /// 发送系统通知；运行环境不支持、未授权或投递失败时执行 `fallback`。
    func post(
        id: String,
        title: String,
        body: String,
        userInfo: [String: String] = [:],
        category: DiagnosticLogCategory = .persist,
        fallback: (@MainActor @Sendable () -> Void)? = nil
    ) {
        guard Self.isSupportedAppBundle else {
            fallback?()
            return
        }

        let capturedID = id
        let capturedTitle = title
        let capturedBody = body
        let capturedUserInfo = userInfo
        let capturedCategory = category
        let capturedFallback = fallback

        UNUserNotificationCenter.current().getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized, .provisional:
                Self.enqueue(
                    id: capturedID,
                    title: capturedTitle,
                    body: capturedBody,
                    userInfo: capturedUserInfo,
                    category: capturedCategory,
                    fallback: capturedFallback
                )
            case .notDetermined:
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
                    if granted {
                        Self.enqueue(
                            id: capturedID,
                            title: capturedTitle,
                            body: capturedBody,
                            userInfo: capturedUserInfo,
                            category: capturedCategory,
                            fallback: capturedFallback
                        )
                    } else {
                        DiagnosticLogger.warn(
                            capturedCategory,
                            "notification not authorized id=\(capturedID) error=\(error?.localizedDescription ?? "-")"
                        )
                        if let capturedFallback {
                            Task { @MainActor in capturedFallback() }
                        }
                    }
                }
            default:
                DiagnosticLogger.warn(
                    capturedCategory,
                    "notification not authorized id=\(capturedID) status=\(settings.authorizationStatus.rawValue)"
                )
                if let capturedFallback {
                    Task { @MainActor in capturedFallback() }
                }
            }
        }
    }

    func removeDelivered(identifiers: [String]) {
        guard Self.isSupportedAppBundle else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    nonisolated private static func enqueue(
        id: String,
        title: String,
        body: String,
        userInfo: [String: String],
        category: DiagnosticLogCategory,
        fallback: (@MainActor @Sendable () -> Void)?
    ) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if !userInfo.isEmpty {
            content.userInfo = userInfo
        }
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            guard let error else { return }
            DiagnosticLogger.error(category, "notification failed id=\(id) error=\(error.localizedDescription)")
            if let fallback {
                Task { @MainActor in fallback() }
            }
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        let identifier = response.notification.request.identifier
        let rawInfo = response.notification.request.content.userInfo
        let action = rawInfo[Self.actionKey] as? String
        let directoryPath = rawInfo[Self.directoryPathKey] as? String
        let markdownPath = rawInfo[Self.markdownPathKey] as? String

        await MainActor.run {
            if identifier == UpdateManager.updateAvailableNotificationID {
                self.onOpenUpdate?()
            } else if action == Self.revealDirectoryAction {
                if let markdownPath, FileManager.default.fileExists(atPath: markdownPath) {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: markdownPath)])
                } else if let directoryPath {
                    NSWorkspace.shared.open(URL(fileURLWithPath: directoryPath, isDirectory: true))
                }
            }
        }
    }
}
