import Foundation

/// Maps a Chromium/Electron helper bundle path back to the host .app and
/// identifies Chromium/Electron/CEF bundles that require explicit AX wake.
public enum ScreenshotAXHostProcess {
    private static let knownLazyAXBundlePrefixes: [String] = [
        "com.google.Chrome",
        "org.chromium.Chromium",
        "com.microsoft.edgemac",
        "com.brave.Browser",
        "company.thebrowser.Browser",
        "com.vivaldi.Vivaldi",
        "com.operasoftware.Opera",
        "com.microsoft.VSCode",
        "com.todesktop.",
        "com.electron.",
        "com.tinyspeck.slackmacgap",
        "com.hnc.Discord",
        "notion.id",
        "md.obsidian",
        "com.figma.Desktop",
        "com.linear",
        "com.bytedance.lark",
        "com.electron.lark",
        "com.tencent.xinWeChat",
        "com.postmanlabs.mac"
    ]

    /// `/Applications/Foo.app/Contents/Frameworks/.../Foo Helper.app` → `/Applications/Foo.app`
    public static func hostBundlePath(fromHelperPath path: String) -> String? {
        guard let range = path.range(of: "/Contents/Frameworks/") else { return nil }
        let host = String(path[..<range.lowerBound])
        guard host.hasSuffix(".app") else { return nil }
        return host
    }

    /// Fast bundle-ID check avoiding filesystem inspection for known Chromium /
    /// Electron / CEF host applications.
    public static func matchesKnownLazyAXBundleIdentifier(_ bundleIdentifier: String?) -> Bool {
        guard let bundleID = bundleIdentifier else { return false }
        for prefix in knownLazyAXBundlePrefixes where bundleID.hasPrefix(prefix) {
            return true
        }
        return false
    }

    /// Returns true only for Chromium/Electron/CEF/helper-backed web host apps
    /// where `AXManualAccessibility` / `AXEnhancedUserInterface` wake is needed.
    /// Keeps native AppKit/SwiftUI/Safari/Xcode apps untouched.
    public static func requiresAccessibilityWake(
        bundleIdentifier: String?,
        frameworkEntries: [String],
        isHelperResolved: Bool
    ) -> Bool {
        if isHelperResolved || matchesKnownLazyAXBundleIdentifier(bundleIdentifier) {
            return true
        }
        for entry in frameworkEntries {
            let lower = entry.lowercased()
            if lower.contains("electron framework")
                || lower.contains("chromium embedded framework")
                || lower.contains("google chrome framework")
                || lower.contains("chromium framework")
                || lower.contains("microsoft edge framework")
                || lower.contains("brave browser framework")
                || lower.contains("arc framework")
                || lower.contains("vivaldi framework")
                || lower.contains("opera framework")
                || lower.contains("helper (renderer).app")
                || lower.contains("helper (gpu).app") {
                return true
            }
        }
        return false
    }
}
