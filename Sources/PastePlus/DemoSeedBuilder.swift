#if PASTEPLUS_DEBUG_TOOLS
import AppKit
import CoreGraphics
import Foundation
import PastePlusCore

/// 往调试版的隔离数据目录写入脱敏的中文或英文演示数据，用于自调试和产品截图。
@MainActor
enum DemoSeedBuilder {
    enum SeedError: LocalizedError {
        case isolatedDataDirectoryRequired
        case insertFailed(String)

        var errorDescription: String? {
            switch self {
            case .isolatedDataDirectoryRequired:
                return "Refusing to seed demo data outside an isolated debug data directory."
            case .insertFailed(let reason):
                return "Failed to insert a demo record: \(reason)"
            }
        }
    }

    /// Seeds realistic, clean localized demo content through `AppState`.
    /// Pass `showcase-en` / `en` for English demo content; defaults to Chinese (`showcase`).
    static func seed(profile: String, into appState: AppState) async throws {
        guard DebugDataDirectory.isIsolated else {
            throw SeedError.isolatedDataDirectoryRequired
        }
        let targetLanguage = DemoSeedProfile.resolvedLanguage(for: profile)
        let isEnglish = targetLanguage == .en
        func pick(_ zh: String, _ en: String) -> String {
            isEnglish ? en : zh
        }

        // 重置后重新加载时，内存里可能还留着旧库的“收集中”文件夹；`load()` 只异步刷新文件夹，
        // 这里先同步刷新一次，否则前几条记录会被加进已不存在的文件夹而写入失败。
        await appState.refreshGroups()

        let fm = FileManager.default
        try fm.createDirectory(at: AppPaths.imagesDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: AppPaths.qrCodesDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: AppPaths.demoFilesDirectory, withIntermediateDirectories: true)

        // Generate 4 crisp vector-drawn demo PNG cards for history, folders, pins, and collage.
        let img1Path = try writeDemoImage(
            named: "demo-card-analytics.png",
            title: pick("季度节奏看板", "Release Roadmap"),
            subtitle: pick("核心模块进度与验收清单", "Core milestones and verification status"),
            accent: NSColor(red: 0.39, green: 0.40, blue: 0.95, alpha: 1),
            style: .barChart,
            isEnglish: isEnglish
        )
        let img2Path = try writeDemoImage(
            named: "demo-card-palette.png",
            title: pick("界面色彩规范", "UI Color Tokens"),
            subtitle: pick("浅色与深色双套主题参考", "Light and dark surface palette reference"),
            accent: NSColor(red: 0.93, green: 0.35, blue: 0.56, alpha: 1),
            style: .swatches,
            isEnglish: isEnglish
        )
        let img3Path = try writeDemoImage(
            named: "demo-card-layout.png",
            title: pick("推文封面版式", "Social Card Layout"),
            subtitle: pick("3:4 卡片排版与留白比例", "3:4 grid rhythm and visual spacing"),
            accent: NSColor(red: 0.06, green: 0.72, blue: 0.51, alpha: 1),
            style: .cards,
            isEnglish: isEnglish
        )
        let img4Path = try writeDemoImage(
            named: "demo-card-checklist.png",
            title: pick("发布走查清单", "Ship Checklist"),
            subtitle: pick("签名、公证、更新说明与安装包核对", "Signing, notarization, release notes & checks"),
            accent: NSColor(red: 0.96, green: 0.62, blue: 0.04, alpha: 1),
            style: .checklist,
            isEnglish: isEnglish
        )

        // Generate clean real local files so Finder file cards display real metadata & Quick Look.
        let pdfURL = AppPaths.demoFilesDirectory.appendingPathComponent(
            pick("产品发布计划.pdf", "Release-Plan.pdf")
        )
        try writeSimplePDF(
            to: pdfURL,
            title: pick("PastePlus 版本发布计划", "PastePlus Release Plan"),
            lines: isEnglish
                ? [
                    "1. Verify clipboard history, folders, and collecting mode",
                    "2. Check screenshot corners, shadows, and long stitching",
                    "3. Complete notarization and update documentation"
                ]
                : [
                    "1. 确认剪贴板历史、收藏夹与收集模式回归通过",
                    "2. 核对截图圆角、阴影与长截图拼接效果",
                    "3. 完成公证并更新官网使用教程"
                ]
        )
        let sheetURL = AppPaths.demoFilesDirectory.appendingPathComponent(
            pick("客户报价单.csv", "Release-Matrix.csv")
        )
        try pick(
            "项目,规格,备注\n标准版,单机买断,支持 macOS 与 Windows\n团队包,5 席位,含内部部署文档\n",
            "Platform,Format,Notes\nmacOS 14+,DMG / ZIP,Notarized local build\nWindows 11,Installer / Portable,Signed Velopack updates\n"
        ).write(to: sheetURL, atomically: true, encoding: .utf8)

        let now = Date()
        let replyText = pick(
            "感谢反馈！这个问题已经记录下来，下个版本会一并修复，有任何使用建议欢迎随时留言。",
            "Thanks for the report! Logged this for the next patch release—feel free to share any other ideas."
        )
        let introText = pick(
            "PastePlus 把剪贴板历史、区域截图标注、长截图、OCR 识别翻译、录屏和拼图收进菜单栏，随手调出即用。",
            "PastePlus keeps clipboard history, annotated screenshots, scrolling capture, OCR, screen recording, and collage in one native menu bar app."
        )
        let leadText = pick(
            "本周发布安排：周三完成体验走查与公证打包，周四更新使用教程和配图，周五推送自动更新。",
            "Launch week schedule: finalize QA and notarization on Wednesday, refresh English docs & screenshots on Thursday, push release on Friday."
        )
        let primarySiteURL = pick("https://pasteplus.akang.store", "https://pasteplus.akang.store/en")
        let secondarySiteURL = pick(
            "https://akang.store/courses/pasteplus-guide/",
            "https://pasteplus.akang.store/en/changelog"
        )
        let finderName = pick("访达", "Finder")
        let notesName = pick("备忘录", "Notes")
        let safariName = pick("Safari 浏览器", "Safari")

        // Insert oldest first so newest appears on the left of the history bar.
        let rReply = ClipboardRecord(
            kind: .text,
            preview: replyText,
            text: replyText,
            sourceApplicationName: pick("微信", "Messages"),
            sourceApplicationBundleIdentifier: pick("com.tencent.xinWeChat", "com.apple.MobileSMS"),
            contentHash: "demo-reply-1",
            createdAt: now.addingTimeInterval(-900),
            lastUsedAt: now.addingTimeInterval(-900),
            favoritedAt: now.addingTimeInterval(-900)
        )
        let rImg4 = ClipboardRecord(
            kind: .image,
            preview: pick("发布走查清单", "Ship Checklist"),
            imagePath: img4Path,
            sourceApplicationName: "PastePlus",
            sourceApplicationBundleIdentifier: "local.pasteplus",
            contentHash: "demo-img-4",
            createdAt: now.addingTimeInterval(-780),
            lastUsedAt: now.addingTimeInterval(-780),
            favoritedAt: now.addingTimeInterval(-780)
        )
        let rImg3 = ClipboardRecord(
            kind: .image,
            preview: pick("推文封面版式", "Social Card Layout"),
            imagePath: img3Path,
            sourceApplicationName: "Figma",
            sourceApplicationBundleIdentifier: "com.figma.Desktop",
            contentHash: "demo-img-3",
            createdAt: now.addingTimeInterval(-660),
            lastUsedAt: now.addingTimeInterval(-660),
            favoritedAt: now.addingTimeInterval(-660)
        )
        let rSheet = ClipboardRecord(
            kind: .file,
            preview: sheetURL.lastPathComponent,
            text: sheetURL.path,
            sourceApplicationName: finderName,
            sourceApplicationBundleIdentifier: "com.apple.finder",
            contentHash: "demo-file-sheet",
            createdAt: now.addingTimeInterval(-540),
            lastUsedAt: now.addingTimeInterval(-540),
            favoritedAt: now.addingTimeInterval(-540)
        )
        let rIntroText = ClipboardRecord(
            kind: .text,
            preview: introText,
            text: introText,
            sourceApplicationName: notesName,
            sourceApplicationBundleIdentifier: "com.apple.Notes",
            contentHash: "demo-intro-text",
            createdAt: now.addingTimeInterval(-420),
            lastUsedAt: now.addingTimeInterval(-420),
            favoritedAt: now.addingTimeInterval(-420)
        )
        let rImg2 = ClipboardRecord(
            kind: .image,
            preview: pick("界面色彩规范", "UI Color Tokens"),
            imagePath: img2Path,
            sourceApplicationName: "Figma",
            sourceApplicationBundleIdentifier: "com.figma.Desktop",
            contentHash: "demo-img-2",
            createdAt: now.addingTimeInterval(-320),
            lastUsedAt: now.addingTimeInterval(-320),
            favoritedAt: now.addingTimeInterval(-320)
        )
        let rPDF = ClipboardRecord(
            kind: .file,
            preview: pdfURL.lastPathComponent,
            text: pdfURL.path,
            sourceApplicationName: finderName,
            sourceApplicationBundleIdentifier: "com.apple.finder",
            contentHash: "demo-file-pdf",
            createdAt: now.addingTimeInterval(-240),
            lastUsedAt: now.addingTimeInterval(-240),
            favoritedAt: now.addingTimeInterval(-240)
        )
        let rColor = ClipboardRecord(
            kind: .text,
            preview: "#6366F1",
            text: "#6366F1",
            sourceApplicationName: "Figma",
            sourceApplicationBundleIdentifier: "com.figma.Desktop",
            contentHash: "demo-color-1",
            createdAt: now.addingTimeInterval(-180),
            lastUsedAt: now.addingTimeInterval(-180),
            favoritedAt: now.addingTimeInterval(-180)
        )
        let rLink2 = ClipboardRecord(
            kind: .link,
            preview: secondarySiteURL,
            text: secondarySiteURL,
            urlString: secondarySiteURL,
            sourceApplicationName: safariName,
            sourceApplicationBundleIdentifier: "com.apple.Safari",
            contentHash: "demo-link-2",
            createdAt: now.addingTimeInterval(-140),
            lastUsedAt: now.addingTimeInterval(-140),
            favoritedAt: now.addingTimeInterval(-140)
        )
        let rLink1 = ClipboardRecord(
            kind: .link,
            preview: primarySiteURL,
            text: primarySiteURL,
            urlString: primarySiteURL,
            sourceApplicationName: safariName,
            sourceApplicationBundleIdentifier: "com.apple.Safari",
            contentHash: "demo-link-1",
            createdAt: now.addingTimeInterval(-100),
            lastUsedAt: now.addingTimeInterval(-100),
            favoritedAt: now.addingTimeInterval(-100)
        )
        let rImg1 = ClipboardRecord(
            kind: .image,
            preview: pick("季度节奏看板", "Release Roadmap"),
            imagePath: img1Path,
            sourceApplicationName: "PastePlus",
            sourceApplicationBundleIdentifier: "local.pasteplus",
            contentHash: "demo-img-1",
            createdAt: now.addingTimeInterval(-60),
            lastUsedAt: now.addingTimeInterval(-60),
            favoritedAt: now.addingTimeInterval(-60)
        )
        let rLeadText = ClipboardRecord(
            kind: .text,
            preview: leadText,
            text: leadText,
            sourceApplicationName: notesName,
            sourceApplicationBundleIdentifier: "com.apple.Notes",
            contentHash: "demo-lead-text",
            createdAt: now.addingTimeInterval(-20),
            lastUsedAt: now.addingTimeInterval(-20),
            favoritedAt: now.addingTimeInterval(-20)
        )

        let orderedRecords = [
            rReply, rImg4, rImg3, rSheet, rIntroText, rImg2,
            rPDF, rColor, rLink2, rLink1, rImg1, rLeadText
        ]
        for record in orderedRecords {
            guard await appState.insertRecord(record) else {
                throw SeedError.insertFailed(appState.persistenceMessage ?? record.preview)
            }
        }

        // Create 3 colored favorite folders; enable collecting mode on the featured media folder.
        _ = await appState.createGroup(
            name: pick("本周项目资料", "Project Docs"),
            colorIndex: 1,
            recordIDs: [rPDF.id, rSheet.id, rLink2.id],
            startCollecting: false
        )
        _ = await appState.createGroup(
            name: pick("客户常用回复", "Saved Replies"),
            colorIndex: 4,
            recordIDs: [rLeadText.id, rReply.id, rLink1.id, rColor.id],
            startCollecting: false
        )
        _ = await appState.createGroup(
            name: pick("公众号配图", "Release Assets"),
            colorIndex: 0,
            recordIDs: [rImg1.id, rImg2.id, rImg3.id, rImg4.id],
            startCollecting: true
        )

        // Create realistic todos across categories (overdue, today, upcoming, completed).
        let cal = Calendar.current
        let yesterday = cal.date(byAdding: .day, value: -1, to: now)
        let todayLater = cal.date(byAdding: .hour, value: 3, to: now)
        let tomorrow = cal.date(byAdding: .day, value: 1, to: now)
        let nextWeek = cal.date(byAdding: .day, value: 4, to: now)

        let releaseCategory = pick("产品发布", "Release")
        let supportCategory = pick("客户跟进", "Support")
        let defaultCategory = TodoFactory.defaultCategoryPath

        let doneTodo = appState.createTodo(
            title: pick("整理双端默认快捷键对照表", "Audit macOS & Windows default shortcuts"),
            detail: pick("核对 macOS 与 Windows 常用快捷键说明", "Keep hotkey cheatsheet aligned across both platforms"),
            categoryPath: releaseCategory,
            dueDate: yesterday,
            priority: .low
        )
        if let doneTodo {
            appState.toggleTodo(doneTodo)
        }
        _ = appState.createTodo(
            title: pick("回复试用用户的权限开启疑问", "Reply to permission setup question"),
            detail: pick("发一份带配图的辅助功能与录屏权限指引", "Share illustrated Accessibility & Screen Recording guide"),
            categoryPath: supportCategory,
            dueDate: nextWeek,
            priority: .normal
        )
        _ = appState.createTodo(
            title: pick("补录自动运镜录屏演示片段", "Record auto-zoom screen capture demo"),
            detail: pick("开启系统声音与麦克风混录，导出 60fps MP4", "Enable system audio + mic mix and export 60fps MP4"),
            categoryPath: releaseCategory,
            externalLinkString: primarySiteURL,
            dueDate: tomorrow,
            priority: .normal
        )
        _ = appState.createTodo(
            title: pick("从收藏夹挑出 4 张配图拼成四宫格", "Build 2x2 collage from Release Assets"),
            detail: pick("用于新版使用指南配图与朋友圈封面", "Export crisp Retina preview for launch docs"),
            categoryPath: defaultCategory,
            dueDate: todayLater,
            priority: .high
        )
        _ = appState.createTodo(
            title: pick("核对新版本发布说明与安装包校验", "Verify release notes and notarized DMG"),
            detail: pick("确认公证回执与自动更新源正常", "Confirm staple ticket and Sparkle update feed"),
            categoryPath: defaultCategory,
            externalLinkString: pick("https://akang.store/apps/pasteplus/", "https://pasteplus.akang.store/en/changelog"),
            dueDate: yesterday,
            priority: .high
        )

        // Generate real scannable QR codes.
        _ = try? appState.createQRCode(from: rLeadText, content: "WIFI:T:WPA;S:Studio-5G;P:Welcome2026;;")
        _ = try? appState.createQRCode(from: rLink2, content: secondarySiteURL)
        _ = try? appState.createQRCode(from: rLink1, content: primarySiteURL)

        // Ensure default light theme and matching locale for consistent showcase.
        appState.updateSettings { settings in
            settings.language = isEnglish ? .en : .zhHans
            settings.theme = .paper
            settings.historyPanelStyle = .cards
            settings.historyPanelPlacement = .bottom
            settings.todoPanelPlacement = .right
            settings.autoHidePanels = false
        }
        await appState.refreshGroups()
        await appState.refreshHistoryPage(query: HistoryQuery())
        appState.persistenceMessage = nil
    }

    private enum DemoCardStyle {
        case barChart
        case swatches
        case cards
        case checklist
    }

    private static func writeDemoImage(
        named filename: String,
        title: String,
        subtitle: String,
        accent: NSColor,
        style: DemoCardStyle,
        isEnglish: Bool
    ) throws -> String {
        let width = 880
        let height = 560
        let url = AppPaths.imagesDirectory.appendingPathComponent(filename)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
            throw NSError(domain: "DemoSeedBuilder", code: 1)
        }
        rep.size = NSSize(width: width, height: height)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = ctx

        // Soft tinted card canvas.
        let bgRect = NSRect(x: 0, y: 0, width: width, height: height)
        accent.withAlphaComponent(0.08).setFill()
        bgRect.fill()

        let cardRect = NSRect(x: 34, y: 34, width: width - 68, height: height - 68)
        let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: 24, yRadius: 24)
        NSColor.white.setFill()
        cardPath.fill()
        NSColor(white: 0.90, alpha: 1).setStroke()
        cardPath.lineWidth = 1.5
        cardPath.stroke()

        // Badge pill.
        let badgeRect = NSRect(x: 70, y: height - 116, width: 112, height: 28)
        let badgePath = NSBezierPath(roundedRect: badgeRect, xRadius: 14, yRadius: 14)
        accent.withAlphaComponent(0.14).setFill()
        badgePath.fill()
        let badgeAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: accent
        ]
        ("PASTEPLUS" as NSString).draw(at: NSPoint(x: 88, y: height - 110), withAttributes: badgeAttrs)

        // Title & subtitle.
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 32, weight: .bold),
            .foregroundColor: NSColor(white: 0.12, alpha: 1)
        ]
        (title as NSString).draw(at: NSPoint(x: 70, y: height - 172), withAttributes: titleAttrs)
        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 17, weight: .regular),
            .foregroundColor: NSColor(white: 0.45, alpha: 1)
        ]
        (subtitle as NSString).draw(at: NSPoint(x: 70, y: height - 206), withAttributes: subAttrs)

        switch style {
        case .barChart:
            let heights: [CGFloat] = [90, 145, 118, 185, 210, 165, 235]
            let barW: CGFloat = 68
            let gap: CGFloat = 26
            for (idx, h) in heights.enumerated() {
                let x = 84 + CGFloat(idx) * (barW + gap)
                let rect = NSRect(x: x, y: 78, width: barW, height: h)
                let p = NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12)
                (idx % 2 == 0 ? accent.withAlphaComponent(0.75) : NSColor(red: 0.05, green: 0.65, blue: 0.91, alpha: 0.85)).setFill()
                p.fill()
            }
        case .swatches:
            let colors: [NSColor] = [
                NSColor(red: 0.93, green: 0.35, blue: 0.56, alpha: 1),
                NSColor(red: 0.96, green: 0.62, blue: 0.04, alpha: 1),
                NSColor(red: 0.39, green: 0.40, blue: 0.95, alpha: 1),
                NSColor(red: 0.06, green: 0.72, blue: 0.51, alpha: 1)
            ]
            for (idx, c) in colors.enumerated() {
                let rect = NSRect(x: 70 + CGFloat(idx) * 188, y: 92, width: 168, height: 210)
                let p = NSBezierPath(roundedRect: rect, xRadius: 20, yRadius: 20)
                c.setFill()
                p.fill()
            }
        case .cards:
            let rects = [
                NSRect(x: 70, y: 180, width: 350, height: 140),
                NSRect(x: 444, y: 180, width: 366, height: 140),
                NSRect(x: 70, y: 80, width: 740, height: 80)
            ]
            for (i, r) in rects.enumerated() {
                let p = NSBezierPath(roundedRect: r, xRadius: 16, yRadius: 16)
                accent.withAlphaComponent(i == 2 ? 0.16 : 0.10).setFill()
                p.fill()
            }
        case .checklist:
            let rows = isEnglish
                ? [
                    "Clipboard history and favorite folders ready",
                    "Rounded corners, shadows & color palette ready",
                    "Auto-zoom recording with mixed audio ready",
                    "Local SQLite storage & Sparkle updates ready"
                ]
                : [
                    "剪贴板历史与收藏夹分组就绪",
                    "截图标注圆角、阴影与色盘就绪",
                    "自动运镜录屏与双路混音就绪",
                    "本地数据与自动更新链路就绪"
                ]
            for (idx, row) in rows.enumerated() {
                let y = CGFloat(275 - idx * 54)
                let rowRect = NSRect(x: 70, y: y, width: 740, height: 40)
                let p = NSBezierPath(roundedRect: rowRect, xRadius: 10, yRadius: 10)
                NSColor(white: 0.965, alpha: 1).setFill()
                p.fill()
                let dot = NSBezierPath(ovalIn: NSRect(x: 86, y: y + 12, width: 16, height: 16))
                accent.setFill()
                dot.fill()
                let rowAttrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 16, weight: .medium),
                    .foregroundColor: NSColor(white: 0.22, alpha: 1)
                ]
                (row as NSString).draw(at: NSPoint(x: 116, y: y + 10), withAttributes: rowAttrs)
            }
        }

        guard let png = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "DemoSeedBuilder", code: 1)
        }
        try png.write(to: url, options: .atomic)
        return url.path
    }

    private static func writeSimplePDF(to url: URL, title: String, lines: [String]) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(url: url as CFURL),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw NSError(domain: "DemoSeedBuilder", code: 2)
        }
        ctx.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 595, height: 842).fill()
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 28, weight: .bold),
            .foregroundColor: NSColor.black
        ]
        (title as NSString).draw(at: NSPoint(x: 56, y: 740), withAttributes: titleAttrs)
        let bodyAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 16, weight: .regular),
            .foregroundColor: NSColor(white: 0.25, alpha: 1)
        ]
        for (i, line) in lines.enumerated() {
            (line as NSString).draw(at: NSPoint(x: 56, y: CGFloat(670 - i * 38)), withAttributes: bodyAttrs)
        }
        NSGraphicsContext.restoreGraphicsState()
        ctx.endPDFPage()
        ctx.closePDF()
    }
}
#endif
