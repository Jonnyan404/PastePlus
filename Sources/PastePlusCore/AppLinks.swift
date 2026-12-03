import Foundation

/// 应用内的对外公开链接；按当前语言路由，与 Windows 端 `UpdateConfig` 保持一致。
public enum AppLinks {
    public static var changelogURL: URL {
        changelogURL(for: AppLocalization.current)
    }

    public static func changelogURL(for language: ResolvedAppLanguage) -> URL {
        let urlString = language == .en
            ? "https://pasteplus.akang.store/en/changelog"
            : "https://pasteplus.akang.store/changelog"
        return URL(string: urlString)!
    }
}
