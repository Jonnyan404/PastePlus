import AppKit
import PastePlusCore
import Sparkle

/// Sparkle 标准界面，只把「已是最新版本」和「更新出错」两个提示换成不阻塞的窗口。
///
/// 标准实现用 `NSAlert.runModal()` 弹这两个提示，弹窗开着时 PastePlus 的全局快捷键
/// 全部排队到关掉弹窗才执行。这里改用 `NonModalAlert`：提示留在屏幕上，快捷键照常用。
/// 其余界面（检查进度、发现新版本、下载安装进度）仍由 Sparkle 标准实现提供，它们本来就不是模态的。
///
/// 两个提示的文案、按钮与 Sparkle 2.9.6 的 `SPUStandardUserDriver` 保持一致；升级 Sparkle 时对照检查。
final class NonModalUpdateUserDriver: SPUStandardUserDriver {
    private static let alertGroup = "update"

    override func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        let nsError = error as NSError
        let alert = NSAlert(error: nsError)
        alert.alertStyle = .informational
        // 先补上「好」，附加按钮才会是第二个。
        if alert.buttons.isEmpty {
            alert.addButton(withTitle: L("好", "OK"))
        }
        let secondaryAction = Self.noUpdateSecondaryAction(for: nsError, alert: alert)
        // 提示与本轮更新会话脱钩：立即确认，Sparkle 随即结束会话并关掉「正在检查」窗口，
        // 提示框自己留在屏幕上，不影响下一次检查。
        acknowledgement()
        NonModalAlert.show(alert, group: Self.alertGroup) { response in
            if response == .alertSecondButtonReturn {
                secondaryAction?()
            }
        }
    }

    override func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        let nsError = error as NSError
        let alert = NSAlert()
        if let recoverySuggestion = nsError.localizedRecoverySuggestion {
            alert.messageText = nsError.localizedDescription
            alert.informativeText = recoverySuggestion
        } else {
            alert.messageText = L("更新出错", "Update Error!")
            alert.informativeText = nsError.localizedDescription
        }
        alert.addButton(withTitle: L("取消更新", "Cancel Update"))
        acknowledgement()
        NonModalAlert.show(alert, group: Self.alertGroup)
    }

    /// 「版本历史」「了解更多…」按钮，规则同 Sparkle 标准实现。
    private static func noUpdateSecondaryAction(for error: NSError, alert: NSAlert) -> (() -> Void)? {
        guard let latest = error.userInfo[SPULatestAppcastItemFoundKey] as? SUAppcastItem else { return nil }
        let rawReason = (error.userInfo[SPUNoUpdateFoundReasonKey] as? NSNumber)?.intValue ?? 0
        switch SPUNoUpdateFoundReason(rawValue: OSStatus(rawReason)) {
        case .onLatestVersion, .onNewerThanLatestVersion:
            guard let url = latest.fullReleaseNotesURL ?? latest.releaseNotesURL else { return nil }
            alert.addButton(withTitle: L("版本历史", "Version History"))
            return { NSWorkspace.shared.open(url) }
        case .systemIsTooOld, .systemIsTooNew, .hardwareDoesNotSupportARM64:
            guard let url = latest.infoURL else { return nil }
            alert.addButton(withTitle: L("了解更多…", "Learn More…"))
            return { NSWorkspace.shared.open(url) }
        default:
            return nil
        }
    }
}
