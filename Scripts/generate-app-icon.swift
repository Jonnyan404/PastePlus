#!/usr/bin/env swift

import Foundation

let rootURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let resourcesURL = rootURL.appendingPathComponent("Resources", isDirectory: true)
let sourceURL = resourcesURL.appendingPathComponent("AppIconSource.png")
let iconsetURL = resourcesURL.appendingPathComponent("AppIcon.iconset", isDirectory: true)
let outputURL = resourcesURL.appendingPathComponent("AppIcon.icns")

let icons: [(name: String, pixels: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

func run(_ executable: String, arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    try process.run()
    process.waitUntilExit()

    if process.terminationStatus != 0 {
        throw NSError(
            domain: "PastePlusIcon",
            code: Int(process.terminationStatus),
            userInfo: [NSLocalizedDescriptionKey: "\(process.executableURL!.lastPathComponent) failed"]
        )
    }
}

try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

for icon in icons {
    try run(
        "/usr/bin/sips",
        arguments: [
            "-z", String(icon.pixels), String(icon.pixels),
            sourceURL.path,
            "--out", iconsetURL.appendingPathComponent(icon.name).path
        ]
    )
}

if FileManager.default.fileExists(atPath: outputURL.path) {
    try FileManager.default.removeItem(at: outputURL)
}

try run(
    "/usr/bin/iconutil",
    arguments: ["-c", "icns", iconsetURL.path, "-o", outputURL.path]
)

print(outputURL.path)
