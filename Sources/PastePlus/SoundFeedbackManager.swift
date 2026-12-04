import AppKit
import Foundation
import PastePlusCore

struct SoundFeedbackCatalog: Equatable, Sendable {
    let systemSounds: [String]
    let coreAudioSounds: [CoreAudioSoundEntry]
    let userSounds: [String]

    static let empty = SoundFeedbackCatalog(
        systemSounds: [],
        coreAudioSounds: [],
        userSounds: []
    )

    func contains(_ choice: SoundChoice) -> Bool {
        switch choice {
        case .none:
            return true
        case let .system(name):
            return systemSounds.contains(name)
        case let .coreAudioSystem(fileName):
            return coreAudioSounds.contains { $0.fileName == fileName }
        case let .userSound(fileName):
            return userSounds.contains(fileName)
        }
    }
}

@MainActor
final class SoundFeedbackManager {
    static let shared = SoundFeedbackManager()

    private static let maxTemplateCacheCount = 32

    private final class PlaybackDelegate: NSObject, NSSoundDelegate, @unchecked Sendable {
        var onFinish: (@Sendable (ObjectIdentifier) -> Void)?

        func sound(_ sound: NSSound, didFinishPlaying flag: Bool) {
            let id = ObjectIdentifier(sound)
            onFinish?(id)
        }
    }

    private(set) var settings: SoundFeedbackSettings = .default
    private(set) var isRecordingSuppressed = false

    private var cooldown = SoundFeedbackCooldownTracker()
    private var templateCache: [SoundChoice: NSSound] = [:]
    private var activeSounds: [ObjectIdentifier: NSSound] = [:]
    private var activeAuditionID: ObjectIdentifier?
    private let playbackDelegate = PlaybackDelegate()

    private init() {
        playbackDelegate.onFinish = { [weak self] id in
            Task { @MainActor [weak self] in
                self?.handleSoundFinished(id: id)
            }
        }
    }

    func updateSettings(_ newSettings: SoundFeedbackSettings) {
        settings = newSettings.clamped()
    }

    func setRecordingSuppressed(_ suppressed: Bool) {
        isRecordingSuppressed = suppressed
    }

    func loadCatalog() -> SoundFeedbackCatalog {
        let fileManager = FileManager.default

        let systemSounds = scanSystemSounds(fileManager: fileManager)
        let coreAudioSounds = SoundFeedbackCatalogSpec.coreAudioWhitelist.filter { entry in
            let path = coreAudioFilePath(for: entry.fileName)
            return fileManager.isReadableFile(atPath: path)
        }
        let userSounds = scanUserSounds(fileManager: fileManager)

        let validUserSoundSet = Set(userSounds.map { $0.lowercased() })
        for key in Array(templateCache.keys) {
            if case let .userSound(fileName) = key,
               !validUserSoundSet.contains(fileName.lowercased()) {
                templateCache.removeValue(forKey: key)
            }
        }

        return SoundFeedbackCatalog(
            systemSounds: systemSounds,
            coreAudioSounds: coreAudioSounds,
            userSounds: userSounds
        )
    }

    @discardableResult
    func play(_ event: SoundFeedbackEvent) -> Bool {
        guard settings.isEnabled else { return false }
        let volume = settings.clamped().volume
        guard volume > 0.001 else { return false }

        let choice = settings.choice(for: event)
        guard choice != .none else { return false }

        let now = ProcessInfo.processInfo.systemUptime
        guard cooldown.shouldPlay(
            event: event,
            now: now,
            isRecordingSuppressed: isRecordingSuppressed
        ) else {
            return false
        }

        guard let template = resolveTemplate(for: choice, fallbackEvent: event) else {
            DiagnosticLogger.info(
                .settings,
                "sound feedback skipped event=\(event.rawValue) reason=unresolved"
            )
            return false
        }

        guard startPlayback(template: template, volume: volume, isAudition: false) else {
            DiagnosticLogger.info(
                .settings,
                "sound feedback skipped event=\(event.rawValue) reason=playFailed"
            )
            return false
        }
        return true
    }

    func audition(
        _ choice: SoundChoice,
        volume: Double? = nil,
        fallbackEvent: SoundFeedbackEvent? = nil
    ) {
        stopAudition()
        guard choice != .none else { return }

        let rawVolume = volume ?? settings.volume
        let clampedVolume = rawVolume.isFinite ? min(max(rawVolume, 0.0), 1.0) : SoundFeedbackSettings.defaultVolume
        guard clampedVolume > 0.001 else { return }

        guard let template = resolveTemplate(for: choice, fallbackEvent: fallbackEvent) else {
            DiagnosticLogger.info(
                .settings,
                "sound audition skipped reason=unresolved"
            )
            return
        }

        if !startPlayback(template: template, volume: clampedVolume, isAudition: true) {
            DiagnosticLogger.info(
                .settings,
                "sound audition skipped reason=playFailed"
            )
        }
    }

    func stopAudition() {
        guard let id = activeAuditionID else { return }
        activeAuditionID = nil
        if let sound = activeSounds.removeValue(forKey: id) {
            sound.delegate = nil
            sound.stop()
        }
    }

    private func startPlayback(template: NSSound, volume: Double, isAudition: Bool) -> Bool {
        guard let copy = template.copy() as? NSSound else {
            return false
        }
        copy.volume = Float(volume)
        copy.delegate = playbackDelegate
        let id = ObjectIdentifier(copy)
        activeSounds[id] = copy
        if isAudition {
            activeAuditionID = id
        }
        guard copy.play() else {
            copy.delegate = nil
            activeSounds.removeValue(forKey: id)
            if activeAuditionID == id {
                activeAuditionID = nil
            }
            return false
        }
        return true
    }

    private func handleSoundFinished(id: ObjectIdentifier) {
        if let sound = activeSounds.removeValue(forKey: id) {
            sound.delegate = nil
        }
        if activeAuditionID == id {
            activeAuditionID = nil
        }
    }

    private func resolveTemplate(
        for choice: SoundChoice,
        fallbackEvent: SoundFeedbackEvent?
    ) -> NSSound? {
        if let template = loadTemplate(for: choice) {
            return template
        }
        if let fallbackEvent,
           let fallback = SoundFeedbackResolution.fallbackChoice(for: choice, event: fallbackEvent) {
            return loadTemplate(for: fallback)
        }
        return nil
    }

    private func loadTemplate(for choice: SoundChoice) -> NSSound? {
        if let cached = templateCache[choice] {
            return cached
        }

        let loaded: NSSound?
        switch choice {
        case .none:
            loaded = nil
        case let .system(name):
            loaded = loadSystemSound(named: name)
        case let .coreAudioSystem(fileName):
            let path = coreAudioFilePath(for: fileName)
            loaded = loadSoundFile(atPath: path)
        case let .userSound(fileName):
            loaded = loadUserSound(fileName: fileName)
        }

        guard let loaded else { return nil }
        if templateCache.count >= Self.maxTemplateCacheCount {
            templateCache.removeAll(keepingCapacity: true)
        }
        templateCache[choice] = loaded
        return loaded
    }

    private func loadSystemSound(named name: String) -> NSSound? {
        if let sound = NSSound(named: NSSound.Name(name)) {
            return sound
        }
        let directoryURL = URL(fileURLWithPath: SoundFeedbackCatalogSpec.systemSoundsDirectoryPath, isDirectory: true)
        for ext in ["aiff", "aif", "caf", "wav"] {
            let candidate = directoryURL.appendingPathComponent("\(name).\(ext)").path
            if let sound = loadSoundFile(atPath: candidate) {
                return sound
            }
        }
        return nil
    }

    private func loadUserSound(fileName: String) -> NSSound? {
        // Prevent path traversal; only plain file names inside standard Sounds directories are allowed.
        guard !fileName.isEmpty,
              !fileName.contains("/"),
              !fileName.contains("\\"),
              fileName != ".",
              fileName != ".." else {
            return nil
        }
        let userDir = userSoundsDirectoryURL()
        let userPath = userDir.appendingPathComponent(fileName).path
        if let sound = loadSoundFile(atPath: userPath) {
            return sound
        }
        let localDir = URL(fileURLWithPath: SoundFeedbackCatalogSpec.localLibrarySoundsDirectoryPath, isDirectory: true)
        let localPath = localDir.appendingPathComponent(fileName).path
        return loadSoundFile(atPath: localPath)
    }

    private func loadSoundFile(atPath path: String) -> NSSound? {
        guard FileManager.default.isReadableFile(atPath: path) else {
            return nil
        }
        return NSSound(contentsOfFile: path, byReference: true)
    }

    private func coreAudioFilePath(for fileName: String) -> String {
        URL(fileURLWithPath: SoundFeedbackCatalogSpec.coreAudioDirectoryPath, isDirectory: true)
            .appendingPathComponent(fileName)
            .path
    }

    private func userSoundsDirectoryURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Sounds", isDirectory: true)
    }

    private func scanSystemSounds(fileManager: FileManager) -> [String] {
        let dirURL = URL(fileURLWithPath: SoundFeedbackCatalogSpec.systemSoundsDirectoryPath, isDirectory: true)
        guard let urls = try? fileManager.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var seenLowercased: Set<String> = []
        var names: [String] = []
        for url in urls {
            let ext = url.pathExtension.lowercased()
            guard SoundFeedbackCatalogSpec.supportedExtensions.contains(ext) else { continue }
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let baseName = url.deletingPathExtension().lastPathComponent
            guard !baseName.isEmpty else { continue }
            let key = baseName.lowercased()
            if seenLowercased.insert(key).inserted {
                names.append(baseName)
            }
        }
        return names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private func scanUserSounds(fileManager: FileManager) -> [String] {
        let directories = [
            userSoundsDirectoryURL(),
            URL(fileURLWithPath: SoundFeedbackCatalogSpec.localLibrarySoundsDirectoryPath, isDirectory: true)
        ]

        var seenLowercased: Set<String> = []
        var files: [String] = []

        for dirURL in directories {
            guard let urls = try? fileManager.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            for url in urls {
                let ext = url.pathExtension.lowercased()
                guard SoundFeedbackCatalogSpec.supportedExtensions.contains(ext) else { continue }
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                let fileName = url.lastPathComponent
                guard !fileName.isEmpty else { continue }
                let key = fileName.lowercased()
                if seenLowercased.insert(key).inserted {
                    files.append(fileName)
                }
            }
        }
        return files.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }
}
