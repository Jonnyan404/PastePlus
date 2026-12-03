import Foundation

public enum ScreenshotAXWakePolicy {
    /// VoiceOver / the app already enabled AX. Do not flip or later clear it.
    public static func shouldSetAttribute(currentValue: Bool?) -> Bool {
        currentValue != true
    }

    /// `nil` means leave the attribute untouched on restore.
    public static func restoreValue(didSet: Bool, previous: Bool?) -> Bool? {
        guard didSet else { return nil }
        return previous ?? false
    }
}
