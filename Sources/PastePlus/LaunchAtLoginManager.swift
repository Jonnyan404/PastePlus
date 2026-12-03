import PastePlusCore
import Foundation
import ServiceManagement

protocol LaunchAtLoginManaging {
    var status: LaunchAtLoginStatus { get }
    func setEnabled(_ enabled: Bool) throws
}

struct ServiceManagementLaunchAtLoginManager: LaunchAtLoginManaging {
    var status: LaunchAtLoginStatus {
        LaunchAtLoginStatus(serviceStatus: SMAppService.mainApp.status)
    }

    func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}

private extension LaunchAtLoginStatus {
    init(serviceStatus: SMAppService.Status) {
        switch serviceStatus {
        case .enabled:
            self = .enabled
        case .notRegistered:
            self = .notRegistered
        case .requiresApproval:
            self = .requiresApproval
        case .notFound:
            self = .notFound
        @unknown default:
            self = .notFound
        }
    }
}

extension LaunchAtLoginStatus {
    var settingsDetail: String {
        switch self {
        case .enabled:
            return L("已开启，登录 macOS 后会自动启动。", "Enabled. PastePlus will launch when you log in to macOS.")
        case .notRegistered, .notFound:
            return L("当前未注册，开启后会在登录 macOS 时自动启动。", "Not registered. Enable to launch PastePlus at login.")
        case .requiresApproval:
            return L("等待 macOS 在“登录项”中批准。", "Waiting for approval in macOS Login Items.")
        }
    }
}
