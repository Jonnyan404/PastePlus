import Foundation

/// Maps a Chromium/Electron helper bundle path back to the host .app.
public enum ScreenshotAXHostProcess {
    /// `/Applications/Foo.app/Contents/Frameworks/.../Foo Helper.app` → `/Applications/Foo.app`
    public static func hostBundlePath(fromHelperPath path: String) -> String? {
        guard let range = path.range(of: "/Contents/Frameworks/") else { return nil }
        let host = String(path[..<range.lowerBound])
        guard host.hasSuffix(".app") else { return nil }
        return host
    }
}
