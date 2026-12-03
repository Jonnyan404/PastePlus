public struct AccessibilityPromptPolicy: Equatable, Sendable {
    private var hasPrompted = false

    public init() {}

    public mutating func shouldPrompt() -> Bool {
        guard !hasPrompted else {
            return false
        }
        hasPrompted = true
        return true
    }

    public mutating func reset() {
        hasPrompted = false
    }
}
