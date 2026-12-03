#!/usr/bin/env swift

import Foundation
import zlib

let rootURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let resourcesURL = rootURL.appendingPathComponent("Resources", isDirectory: true)
let sourceURL = resourcesURL.appendingPathComponent("AppIconSource.png")
let iconsetURL = resourcesURL.appendingPathComponent("AppIcon.iconset", isDirectory: true)
let outputURL = resourcesURL.appendingPathComponent("AppIcon.icns")

/// 生成 `.iconset` 与 `.icns` 所需的全部标准尺寸；直接打包无损优化后的 PNG，
/// 避开 `iconutil -c icns` 重新编码导致的约 170 KB 无效膨胀。
let iconEntries: [(name: String, pixels: Int, icnsType: String)] = [
    ("icon_16x16.png", 16, "icp4"),
    ("icon_16x16@2x.png", 32, "ic11"),
    ("icon_32x32.png", 32, "icp5"),
    ("icon_32x32@2x.png", 64, "ic12"),
    ("icon_128x128.png", 128, "ic07"),
    ("icon_128x128@2x.png", 256, "ic13"),
    ("icon_256x256.png", 256, "ic08"),
    ("icon_256x256@2x.png", 512, "ic14"),
    ("icon_512x512.png", 512, "ic09"),
    ("icon_512x512@2x.png", 1024, "ic10")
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

func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
    (UInt32(data[offset]) << 24)
        | (UInt32(data[offset + 1]) << 16)
        | (UInt32(data[offset + 2]) << 8)
        | UInt32(data[offset + 3])
}

func appendUInt32BE(_ value: UInt32, to data: inout Data) {
    var big = value.bigEndian
    withUnsafeBytes(of: &big) { data.append(contentsOf: $0) }
}

func paethPredictor(_ a: Int, _ b: Int, _ c: Int) -> UInt8 {
    let p = a + b - c
    let pa = abs(p - a)
    let pb = abs(p - b)
    let pc = abs(p - c)
    if pa <= pb && pa <= pc { return UInt8(a) }
    if pb <= pc { return UInt8(b) }
    return UInt8(c)
}

func zlibInflate(_ input: Data, expectedSize: Int) -> Data? {
    var output = Data(count: max(expectedSize, 64))
    var stream = z_stream()
    let initStatus = inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
    guard initStatus == Z_OK else { return nil }
    defer { inflateEnd(&stream) }

    var produced = 0
    var status: Int32 = Z_OK
    input.withUnsafeBytes { rawIn in
        guard let inPtr = rawIn.bindMemory(to: Bytef.self).baseAddress else { return }
        stream.next_in = UnsafeMutablePointer(mutating: inPtr)
        stream.avail_in = uInt(input.count)
        while status == Z_OK {
            if produced == output.count {
                output.count *= 2
            }
            let outCapacity = output.count
            let remaining = outCapacity - produced
            output.withUnsafeMutableBytes { rawOut in
                guard let outPtr = rawOut.bindMemory(to: Bytef.self).baseAddress else { return }
                stream.next_out = outPtr.advanced(by: produced)
                stream.avail_out = uInt(remaining)
                status = inflate(&stream, Z_NO_FLUSH)
                produced = outCapacity - Int(stream.avail_out)
            }
        }
    }
    guard status == Z_STREAM_END else { return nil }
    output.count = produced
    return output
}

func zlibDeflate(_ input: Data, strategy: Int32) -> Data? {
    var stream = z_stream()
    let initStatus = deflateInit2_(
        &stream,
        Z_BEST_COMPRESSION,
        Z_DEFLATED,
        15,
        9,
        strategy,
        ZLIB_VERSION,
        Int32(MemoryLayout<z_stream>.size)
    )
    guard initStatus == Z_OK else { return nil }
    defer { deflateEnd(&stream) }

    var capacity = Int(deflateBound(&stream, uLong(input.count))) + 64
    var output = Data(count: capacity)
    var status: Int32 = Z_OK
    var produced = 0
    input.withUnsafeBytes { rawIn in
        guard let inPtr = rawIn.bindMemory(to: Bytef.self).baseAddress else { return }
        stream.next_in = UnsafeMutablePointer(mutating: inPtr)
        stream.avail_in = uInt(input.count)
        while status == Z_OK {
            if produced == capacity {
                capacity *= 2
                output.count = capacity
            }
            output.withUnsafeMutableBytes { rawOut in
                guard let outPtr = rawOut.bindMemory(to: Bytef.self).baseAddress else { return }
                stream.next_out = outPtr.advanced(by: produced)
                stream.avail_out = uInt(capacity - produced)
                status = deflate(&stream, Z_FINISH)
                produced = capacity - Int(stream.avail_out)
            }
        }
    }
    guard status == Z_STREAM_END else { return nil }
    output.count = produced
    return output
}

func makePNGChunk(type: String, payload: Data) -> Data {
    let typeBytes = Data(type.utf8)
    var crcInput = Data(capacity: 4 + payload.count)
    crcInput.append(typeBytes)
    crcInput.append(payload)
    let crc: UInt32 = crcInput.withUnsafeBytes { raw in
        guard let ptr = raw.bindMemory(to: Bytef.self).baseAddress else { return 0 }
        return UInt32(truncatingIfNeeded: crc32(0, ptr, uInt(crcInput.count)))
    }
    var chunk = Data(capacity: 12 + payload.count)
    appendUInt32BE(UInt32(payload.count), to: &chunk)
    chunk.append(typeBytes)
    chunk.append(payload)
    appendUInt32BE(crc, to: &chunk)
    return chunk
}

/// 纯 Swift 无损 PNG 重压缩：直接对 `IDAT` 解压后的原始像素试探全部 5 种行滤波与 zlib 策略，
/// 保证像素字节 100% 一致（含半透明通道，不经过预乘转换），且不依赖任何第三方工具。
func optimizePNGLosslessly(_ original: Data) -> Data {
    let signature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    guard original.count > 33, original.prefix(8) == signature else { return original }

    var ihdr: Data?
    var colorChunks: [(String, Data)] = []
    var idat = Data()
    let preservedColorTypes: Set<String> = ["iCCP", "sRGB", "gAMA", "cHRM", "PLTE", "tRNS"]

    var offset = 8
    while offset + 12 <= original.count {
        let length = Int(readUInt32BE(original, at: offset))
        guard offset + 12 + length <= original.count else { return original }
        let type = String(decoding: original[(offset + 4)..<(offset + 8)], as: UTF8.self)
        let payload = original[(offset + 8)..<(offset + 8 + length)]
        offset += 12 + length

        switch type {
        case "IHDR":
            ihdr = Data(payload)
        case "IDAT":
            idat.append(payload)
        case "IEND":
            offset = original.count
        default:
            if preservedColorTypes.contains(type) {
                colorChunks.append((type, Data(payload)))
            }
        }
    }

    guard let ihdr, ihdr.count == 13 else { return original }
    let width = Int(readUInt32BE(ihdr, at: 0))
    let height = Int(readUInt32BE(ihdr, at: 4))
    let bitDepth = Int(ihdr[8])
    let colorType = Int(ihdr[9])
    let interlace = Int(ihdr[12])

    // 仅处理常见非交错 8-bit PNG（Gray / RGB / GrayA / RGBA），其余格式原样保留。
    let channels: Int
    switch colorType {
    case 0: channels = 1
    case 2: channels = 3
    case 4: channels = 2
    case 6: channels = 4
    default: return original
    }
    guard bitDepth == 8, interlace == 0, width > 0, height > 0 else { return original }

    let bpp = channels
    let stride = width * bpp
    let expected = height * (stride + 1)
    guard let inflated = zlibInflate(idat, expectedSize: expected), inflated.count == expected else {
        return original
    }

    // 1) 还原原始未滤波像素行
    var rawPixels = [UInt8](repeating: 0, count: height * stride)
    inflated.withUnsafeBytes { buf in
        guard let src = buf.bindMemory(to: UInt8.self).baseAddress else { return }
        for y in 0..<height {
            let filter = src[y * (stride + 1)]
            let rowSrc = y * (stride + 1) + 1
            let rowDst = y * stride
            let prevDst = (y - 1) * stride
            for x in 0..<stride {
                let v = Int(src[rowSrc + x])
                let a = x >= bpp ? Int(rawPixels[rowDst + x - bpp]) : 0
                let b = y > 0 ? Int(rawPixels[prevDst + x]) : 0
                let c = (x >= bpp && y > 0) ? Int(rawPixels[prevDst + x - bpp]) : 0
                let recon: Int
                switch filter {
                case 0: recon = v
                case 1: recon = (v + a) & 0xFF
                case 2: recon = (v + b) & 0xFF
                case 3: recon = (v + ((a + b) >> 1)) & 0xFF
                case 4: recon = (v + Int(paethPredictor(a, b, c))) & 0xFF
                default: recon = v
                }
                rawPixels[rowDst + x] = UInt8(recon)
            }
        }
    }

    // 2) 构造自适应（min-SAD）与固定 Paeth / Sub / Up 滤波流，配合 zlib-9 择优
    func encodeFiltered(fixedFilter: UInt8?) -> Data {
        var out = Data(count: expected)
        var trial = [UInt8](repeating: 0, count: stride)
        var bestRow = [UInt8](repeating: 0, count: stride)
        out.withUnsafeMutableBytes { rawOut in
            guard let dst = rawOut.bindMemory(to: UInt8.self).baseAddress else { return }
            for y in 0..<height {
                let rowOff = y * stride
                let prevOff = (y - 1) * stride
                let candidates: [UInt8] = fixedFilter.map { [$0] } ?? [0, 1, 2, 3, 4]
                var bestScore = Int.max
                var bestFilter: UInt8 = 0
                for f in candidates {
                    var score = 0
                    for x in 0..<stride {
                        let cur = Int(rawPixels[rowOff + x])
                        let a = x >= bpp ? Int(rawPixels[rowOff + x - bpp]) : 0
                        let b = y > 0 ? Int(rawPixels[prevOff + x]) : 0
                        let c = (x >= bpp && y > 0) ? Int(rawPixels[prevOff + x - bpp]) : 0
                        let diff: Int
                        switch f {
                        case 0: diff = cur
                        case 1: diff = (cur - a) & 0xFF
                        case 2: diff = (cur - b) & 0xFF
                        case 3: diff = (cur - ((a + b) >> 1)) & 0xFF
                        default: diff = (cur - Int(paethPredictor(a, b, c))) & 0xFF
                        }
                        trial[x] = UInt8(diff)
                        let signed = diff < 128 ? diff : 256 - diff
                        score += signed
                        if score >= bestScore { break }
                    }
                    if score < bestScore {
                        bestScore = score
                        bestFilter = f
                        swap(&trial, &bestRow)
                    }
                }
                let outOff = y * (stride + 1)
                dst[outOff] = bestFilter
                bestRow.withUnsafeBufferPointer { ptr in
                    dst.advanced(by: outOff + 1).update(from: ptr.baseAddress!, count: stride)
                }
            }
        }
        return out
    }

    var bestIDAT: Data?
    let filterModes: [UInt8?] = [nil, 4, 1, 2, 0]
    let strategies: [Int32] = [Z_DEFAULT_STRATEGY, Z_FILTERED]
    for mode in filterModes {
        let filtered = encodeFiltered(fixedFilter: mode)
        for strat in strategies {
            if let compressed = zlibDeflate(filtered, strategy: strat) {
                if bestIDAT == nil || compressed.count < bestIDAT!.count {
                    bestIDAT = compressed
                }
            }
        }
    }

    guard let bestIDAT else { return original }
    var candidate = Data()
    candidate.append(signature)
    candidate.append(makePNGChunk(type: "IHDR", payload: ihdr))
    for (type, payload) in colorChunks {
        candidate.append(makePNGChunk(type: type, payload: payload))
    }
    candidate.append(makePNGChunk(type: "IDAT", payload: bestIDAT))
    candidate.append(makePNGChunk(type: "IEND", payload: Data()))
    return candidate.count < original.count ? candidate : original
}

func findExecutable(_ name: String) -> String? {
    for dir in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"] {
        let path = "\(dir)/\(name)"
        if FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
    }
    return nil
}

let forceRegenerate = CommandLine.arguments.contains("--force")
let scriptURL = URL(fileURLWithPath: #filePath)
if !forceRegenerate,
   let outAttr = try? FileManager.default.attributesOfItem(atPath: outputURL.path),
   let outSize = outAttr[.size] as? NSNumber, outSize.intValue > 0,
   let outDate = outAttr[.modificationDate] as? Date,
   let srcDate = (try? FileManager.default.attributesOfItem(atPath: sourceURL.path))?[.modificationDate] as? Date,
   let scriptDate = (try? FileManager.default.attributesOfItem(atPath: scriptURL.path))?[.modificationDate] as? Date,
   outDate >= srcDate && outDate >= scriptDate
{
    print(outputURL.path)
    exit(0)
}

try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

let oxipngPath = findExecutable("oxipng")
var optimizedByPixels: [Int: Data] = [:]

for pixels in Set(iconEntries.map(\.pixels)).sorted() {
    let tempURL = iconsetURL.appendingPathComponent(".tmp_\(pixels).png")
    defer { try? FileManager.default.removeItem(at: tempURL) }
    try run(
        "/usr/bin/sips",
        arguments: [
            "-z", String(pixels), String(pixels),
            sourceURL.path,
            "--out", tempURL.path
        ]
    )
    if let oxipngPath {
        try? run(oxipngPath, arguments: ["-o", "4", "--strip", "safe", "--quiet", tempURL.path])
    }
    let raw = try Data(contentsOf: tempURL)
    optimizedByPixels[pixels] = optimizePNGLosslessly(raw)
}

var icnsBody = Data()
for entry in iconEntries {
    guard let pngData = optimizedByPixels[entry.pixels] else { continue }
    try pngData.write(to: iconsetURL.appendingPathComponent(entry.name), options: .atomic)
    icnsBody.append(contentsOf: entry.icnsType.utf8)
    appendUInt32BE(UInt32(pngData.count + 8), to: &icnsBody)
    icnsBody.append(pngData)
}

var icnsData = Data(capacity: icnsBody.count + 8)
icnsData.append(contentsOf: "icns".utf8)
appendUInt32BE(UInt32(icnsBody.count + 8), to: &icnsData)
icnsData.append(icnsBody)

if FileManager.default.fileExists(atPath: outputURL.path) {
    try FileManager.default.removeItem(at: outputURL)
}
try icnsData.write(to: outputURL, options: .atomic)

print(outputURL.path)
