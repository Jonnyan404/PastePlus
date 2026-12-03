import AppKit
import PastePlusCore
import Sparkle
import UserNotifications

/// 管理 Sparkle 自动更新；未配置正式 Appcast 时，开发构建保持静默。
///
/// PastePlus 是常驻菜单栏的后台应用，Sparkle 的默认行为在这里有两个缺口：
/// 定时检查发现的新版本要等应用被激活才弹窗，「自动安装」要等应用退出才安装。
/// 两者在菜单栏应用里几乎不会发生，所以这里改用系统通知提醒，并在空闲时主动安装重启。
@MainActor
final class UpdateManager: NSObject, ObservableObject {
    /// 定时自动检查更新。
    @Published private(set) var automaticallyChecks = false
    /// 发现新版本后在后台下载并自动安装。
    @Published private(set) var automaticallyInstalls = false
    @Published private(set) var lastCheckDate: Date?
    /// 定时检查发现、尚未处理的新版本号（如 `0.18.7`）。
    @Published private(set) var availableVersion: String?
    /// 已下载完成、等待空闲时安装的版本号。
    @Published private(set) var pendingInstallVersion: String?
    /// 正在后台下载的版本号；下载期间 Sparkle 不接受新的检查。
    @Published private(set) var downloadingVersion: String?

    /// 正在截图、录屏或有面板、贴图在屏幕上时返回 true，自动安装会推迟。
    var isBusy: () -> Bool = { false }

    private var updater: SPUUpdater?
    /// Sparkle 标准界面，只把它的模态提示换成不阻塞快捷键的窗口；`SPUUpdater` 不保证持有它，自己留一份。
    private var userDriver: NonModalUpdateUserDriver?
    private var immediateInstallHandler: (() -> Void)?
    private var installRetryTimer: Timer?
    private var hasStarted = false
    /// 当前这轮检查是用户手动点出来的，由 Sparkle 自己的窗口展示进度。
    private var isManualCheckInFlight = false

    private static let pendingVersionKey = "PastePlusPendingAutoUpdateVersion"
    private static let pendingDisplayVersionKey = "PastePlusPendingAutoUpdateDisplayVersion"
    nonisolated private static let updateAvailableNotificationID = "local.pasteplus.update.available"
    private static let updateInstalledNotificationID = "local.pasteplus.update.installed"
    private static let installRetryInterval: TimeInterval = 30

    var isConfigured: Bool { updater != nil }

    override init() {
        super.init()
        let bundle = Bundle.main
        let feedURL = (bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let publicKey = (bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let feedURL, !feedURL.isEmpty, let publicKey, !publicKey.isEmpty else { return }
        let userDriver = NonModalUpdateUserDriver(hostBundle: bundle, delegate: self)
        self.userDriver = userDriver
        updater = SPUUpdater(hostBundle: bundle, applicationBundle: bundle, userDriver: userDriver, delegate: self)
    }

    /// 应用启动完成后调用：启动定时检查，并补发「已自动更新」通知。
    func start() {
        guard let updater, !hasStarted else { return }
        hasStarted = true
        UNUserNotificationCenter.current().delegate = self
        do {
            try updater.start()
        } catch {
            let nsError = error as NSError
            DiagnosticLogger.error(.update, "updater start failed code=\(nsError.code) \(nsError.localizedDescription)")
            return
        }
        refreshState()
        DiagnosticLogger.info(
            .update,
            "updater started autoCheck=\(updater.automaticallyChecksForUpdates)"
                + " autoInstall=\(updater.automaticallyDownloadsUpdates)"
                + " interval=\(Int(updater.updateCheckInterval))"
                + " lastCheck=\(updater.lastUpdateCheckDate.map { "\($0)" } ?? "never")"
        )
        announceFinishedAutomaticUpdateIfNeeded()
    }

    /// 手动触发一次带界面的更新检查；已有待处理的新版本时把它带到前台。
    /// 每种状态都给用户一个看得见的结果：后台已下载好就问是否立即安装，正在下载就说明进度。
    func checkForUpdates() {
        guard let updater else { return }
        // 后台应用的窗口默认不会到最前，先激活应用。
        NSApp.activate(ignoringOtherApps: true)
        if immediateInstallHandler != nil {
            DiagnosticLogger.info(.update, "manual check: update already downloaded")
            confirmInstallingPendingUpdate()
            return
        }
        guard updater.canCheckForUpdates else {
            DiagnosticLogger.warn(
                .update,
                "manual check busy sessionInProgress=\(updater.sessionInProgress)"
                    + " downloading=\(downloadingVersion ?? "-")"
            )
            let alert = NSAlert()
            if let downloadingVersion {
                alert.messageText = L("正在下载 PastePlus v\(downloadingVersion)", "Downloading PastePlus v\(downloadingVersion)")
                alert.informativeText = L("新版本正在后台下载，下载完成后会自动安装并发送系统通知。", "The update is downloading in the background and will install automatically when ready.")
            } else {
                alert.messageText = L("正在检查更新", "Checking for Updates")
                alert.informativeText = L("上一次检查还没有结束，请稍后再试。", "An update check is already in progress. Try again shortly.")
            }
            alert.addButton(withTitle: L("好", "OK"))
            NonModalAlert.show(alert, group: "update")
            return
        }
        DiagnosticLogger.info(.update, "manual check")
        isManualCheckInFlight = true
        updater.checkForUpdates()
    }

    /// 用户主动来查更新时不再等空闲，确认后直接安装并重启。
    private func confirmInstallingPendingUpdate() {
        let alert = NSAlert()
        let versionLabel = pendingInstallVersion.map { "v\($0)" } ?? L("新版本", "new version")
        alert.messageText = L("PastePlus \(versionLabel) 已下载", "PastePlus \(versionLabel) Downloaded")
        alert.informativeText = L("安装需要重新打开 PastePlus，屏幕上的贴图会被关闭。不安装的话，会在面板和贴图都关闭后自动安装。", "Installing will relaunch PastePlus and close any pinned items on screen. Otherwise, it will install automatically once panels and pins are closed.")
        alert.addButton(withTitle: L("立即安装", "Install Now"))
        alert.addButton(withTitle: L("稍后", "Later"))
        // 不用模态弹窗：提示开着时 PastePlus 的快捷键照常可用。
        NonModalAlert.show(alert, group: "update") { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.installPendingUpdate()
        }
    }

    func setAutomaticallyChecks(_ enabled: Bool) {
        guard let updater = updater else { return }
        updater.automaticallyChecksForUpdates = enabled
        refreshState()
        DiagnosticLogger.info(.update, "autoCheck=\(enabled)")
        if enabled { requestNotificationAuthorization() }
    }

    func setAutomaticallyInstalls(_ enabled: Bool) {
        guard let updater = updater else { return }
        updater.automaticallyDownloadsUpdates = enabled
        refreshState()
        DiagnosticLogger.info(.update, "autoInstall=\(enabled)")
        guard enabled else { return }
        requestNotificationAuthorization()
        // 刚打开开关时马上查一次，不用等到下一个定时检查。
        if updater.automaticallyChecksForUpdates, !updater.sessionInProgress {
            updater.checkForUpdatesInBackground()
        }
    }

    private func refreshState() {
        guard let updater = updater else { return }
        automaticallyChecks = updater.automaticallyChecksForUpdates
        automaticallyInstalls = updater.automaticallyDownloadsUpdates
        lastCheckDate = updater.lastUpdateCheckDate
    }

    // MARK: - Automatic install

    /// 空闲时立刻安装并重启；忙碌时每隔一会儿再试，应用退出时 Sparkle 也会安装。
    private func installPendingUpdateWhenIdle() {
        guard immediateInstallHandler != nil else { return }
        if isBusy() {
            guard installRetryTimer == nil else { return }
            installRetryTimer = Timer.scheduledTimer(
                withTimeInterval: Self.installRetryInterval,
                repeats: true
            ) { [weak self] _ in
                Task { @MainActor in self?.installPendingUpdateWhenIdle() }
            }
            return
        }
        installPendingUpdate()
    }

    private func installPendingUpdate() {
        guard let handler = immediateInstallHandler else { return }
        installRetryTimer?.invalidate()
        installRetryTimer = nil
        immediateInstallHandler = nil
        DiagnosticLogger.info(.update, "installing downloaded update version=\(pendingInstallVersion ?? "-")")
        handler()
    }

    private func announceFinishedAutomaticUpdateIfNeeded() {
        let defaults = UserDefaults.standard
        guard let pendingVersion = defaults.string(forKey: Self.pendingVersionKey) else { return }
        let displayVersion = defaults.string(forKey: Self.pendingDisplayVersionKey) ?? pendingVersion
        defaults.removeObject(forKey: Self.pendingVersionKey)
        defaults.removeObject(forKey: Self.pendingDisplayVersionKey)
        let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        guard currentVersion == pendingVersion else {
            DiagnosticLogger.warn(
                .update,
                "automatic update not applied pending=\(pendingVersion) current=\(currentVersion ?? "-")"
            )
            return
        }
        DiagnosticLogger.info(.update, "automatic update applied version=\(displayVersion) build=\(pendingVersion)")
        postNotification(
            id: Self.updateInstalledNotificationID,
            title: L("PastePlus 已更新到 v\(displayVersion)", "PastePlus Updated to v\(displayVersion)"),
            body: L("新版本已自动安装并重新打开。", "The new version was installed automatically and relaunched.")
        )
    }

    // MARK: - Notifications

    private func requestNotificationAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
            DiagnosticLogger.info(
                .update,
                "notification authorization granted=\(granted) error=\(error?.localizedDescription ?? "-")"
            )
        }
    }

    /// 发送系统通知；用户没有授权通知时执行 `fallback`。
    private func postNotification(
        id: String,
        title: String,
        body: String,
        fallback: (@MainActor @Sendable () -> Void)? = nil
    ) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else {
                DiagnosticLogger.warn(.update, "notification not authorized id=\(id)")
                if let fallback {
                    Task { @MainActor in fallback() }
                }
                return
            }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil)) { error in
                if let error {
                    DiagnosticLogger.error(.update, "notification failed id=\(id) error=\(error.localizedDescription)")
                }
            }
        }
    }

    private func clearUpdateAvailableReminder() {
        availableVersion = nil
        UNUserNotificationCenter.current().removeDeliveredNotifications(
            withIdentifiers: [Self.updateAvailableNotificationID]
        )
    }
}

// MARK: - SPUUpdaterDelegate

extension UpdateManager: SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        DiagnosticLogger.info(.update, "found update version=\(item.displayVersionString) build=\(item.versionString)")
        // 后台检查且开了自动安装时，Sparkle 接下来会静默下载。
        if !isManualCheckInFlight, updater.automaticallyDownloadsUpdates, !item.isInformationOnlyUpdate {
            downloadingVersion = item.displayVersionString
        }
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
        DiagnosticLogger.info(.update, "no update: \(error.localizedDescription)")
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        let nsError = error as NSError
        // 「已是最新版本」也走这里，不算故障。
        downloadingVersion = nil
        guard nsError.domain != SUSparkleErrorDomain || nsError.code != 1001 else { return }
        DiagnosticLogger.error(
            .update,
            "update aborted domain=\(nsError.domain) code=\(nsError.code) \(error.localizedDescription)"
        )
    }

    func updater(
        _ updater: SPUUpdater,
        didFinishUpdateCycleFor updateCheck: SPUUpdateCheck,
        error: Error?
    ) {
        refreshState()
        isManualCheckInFlight = false
        downloadingVersion = nil
        DiagnosticLogger.info(
            .update,
            "cycle finished check=\(updateCheck.rawValue) error=\(error?.localizedDescription ?? "-")"
        )
    }

    /// 后台下载完成。菜单栏应用很少退出，所以不等退出，空闲时直接安装并重启。
    func updater(
        _ updater: SPUUpdater,
        willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
    ) -> Bool {
        let defaults = UserDefaults.standard
        defaults.set(item.versionString, forKey: Self.pendingVersionKey)
        defaults.set(item.displayVersionString, forKey: Self.pendingDisplayVersionKey)
        pendingInstallVersion = item.displayVersionString
        downloadingVersion = nil
        self.immediateInstallHandler = immediateInstallHandler
        DiagnosticLogger.info(
            .update,
            "update downloaded version=\(item.displayVersionString) build=\(item.versionString) busy=\(isBusy())"
        )
        // 让 Sparkle 先结束本次下载流程，再触发安装。
        DispatchQueue.main.async { [weak self] in
            self?.installPendingUpdateWhenIdle()
        }
        return true
    }
}

// MARK: - SPUStandardUserDriverDelegate

extension UpdateManager: @preconcurrency SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    /// 定时检查发现的新版本一律由我们用系统通知提醒，不依赖应用恰好处于激活状态。
    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        false
    }

    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        guard !handleShowingUpdate else { return }
        let version = update.displayVersionString
        availableVersion = version
        DiagnosticLogger.info(.update, "scheduled update reminder version=\(version)")
        postNotification(
            id: Self.updateAvailableNotificationID,
            title: L("PastePlus v\(version) 可以更新了", "PastePlus v\(version) Available"),
            body: L("点按查看更新内容并安装。", "Click to view release notes and install."),
            fallback: { [weak self] in self?.checkForUpdates() }
        )
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        clearUpdateAvailableReminder()
    }

    func standardUserDriverWillFinishUpdateSession() {
        clearUpdateAvailableReminder()
    }
}

// MARK: - UNUserNotificationCenterDelegate

extension UpdateManager: UNUserNotificationCenterDelegate {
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
        let identifier = response.notification.request.identifier
        guard identifier == Self.updateAvailableNotificationID,
              response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        await MainActor.run { self.checkForUpdates() }
    }
}
