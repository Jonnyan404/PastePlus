import AppKit
import Foundation
import PastePlusCore

enum CollectionExportStatus: Sendable {
    case started(String)
    case alreadyExporting(String)
    case succeeded(String, CollectionMarkdownExportResult)
    case empty(String)
    case failed(String, String)
}

extension AppState {
    func isExportingGroup(_ id: UUID) -> Bool {
        exportingGroupIDs.contains(id)
    }

    func cancelActiveExports() {
        for task in collectionExportTasks.values {
            task.cancel()
        }
        collectionExportTasks.removeAll()
        exportingGroupIDs.removeAll()
    }

    func exportCollectionAsMarkdown(
        _ group: ClipboardGroup,
        onStatus: (@MainActor (CollectionExportStatus) -> Void)? = nil
    ) {
        if exportingGroupIDs.contains(group.id) {
            onStatus?(.alreadyExporting(group.name))
            return
        }

        exportingGroupIDs.insert(group.id)
        onStatus?(.started(group.name))

        let groupID = group.id
        let groupName = group.name
        let configuredPath = settings.markdownExportDirectoryPath

        let task = Task(priority: .utility) { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.exportingGroupIDs.remove(groupID)
                self.collectionExportTasks.removeValue(forKey: groupID)
            }

            do {
                let records = try await self.fetchAllGroupMembersForExport(groupID: groupID)
                let exportTask = Task.detached(priority: .utility) {
                    try ClipboardCollectionMarkdownExport.export(
                        collectionName: groupName,
                        records: records,
                        configuredPath: configuredPath
                    )
                }
                let result = try await withTaskCancellationHandler {
                    try await exportTask.value
                } onCancel: {
                    exportTask.cancel()
                }

                DiagnosticLogger.info(
                    .persist,
                    "collection markdown export ok id=\(groupID) records=\(result.recordCount) images=\(result.exportedImageCount) missing=\(result.missingImageCount) fallback=\(result.usedFallbackDirectory)"
                )

                let title = L("已导出「\(groupName)」", "Exported \"\(groupName)\"")
                let parentFolderName = result.directoryURL.deletingLastPathComponent().lastPathComponent
                let body = Self.formatExportNotificationBody(result: result, parentFolderName: parentFolderName)

                AppNotificationCenter.shared.post(
                    id: "local.pasteplus.export.md.\(UUID().uuidString)",
                    title: title,
                    body: body,
                    userInfo: [
                        AppNotificationCenter.actionKey: AppNotificationCenter.revealDirectoryAction,
                        AppNotificationCenter.directoryPathKey: result.directoryURL.path,
                        AppNotificationCenter.markdownPathKey: result.markdownFileURL.path
                    ],
                    category: .persist,
                    fallback: { [weak self] in
                        self?.permissionMessage = "\(title)：\(body)"
                    }
                )
                onStatus?(.succeeded(groupName, result))
            } catch is CancellationError {
                return
            } catch CollectionMarkdownExportError.emptyCollection {
                if let onStatus {
                    onStatus(.empty(groupName))
                } else {
                    self.permissionMessage = L(
                        "收藏夹「\(groupName)」是空的，没有可导出的内容。",
                        "Collection \"\(groupName)\" is empty; nothing to export."
                    )
                }
            } catch {
                let reason = error.localizedDescription
                DiagnosticLogger.error(
                    .persist,
                    "collection markdown export failed id=\(groupID) error=\(reason)"
                )
                let title = L("导出「\(groupName)」失败", "Failed to export \"\(groupName)\"")
                AppNotificationCenter.shared.post(
                    id: "local.pasteplus.export.md.err.\(UUID().uuidString)",
                    title: title,
                    body: reason,
                    category: .persist,
                    fallback: { [weak self] in
                        self?.permissionMessage = "\(title)：\(reason)"
                    }
                )
                onStatus?(.failed(groupName, reason))
            }
        }
        collectionExportTasks[groupID] = task
    }

    static func revealExportedMarkdown(markdownPath: String, directoryPath: String) {
        if FileManager.default.fileExists(atPath: markdownPath) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: markdownPath)])
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: directoryPath, isDirectory: true))
        }
    }

    private static func formatExportNotificationBody(
        result: CollectionMarkdownExportResult,
        parentFolderName: String
    ) -> String {
        var zhParts = ["共 \(result.recordCount) 条记录"]
        var enParts = ["\(result.recordCount) items"]
        if result.exportedImageCount > 0 {
            zhParts.append("\(result.exportedImageCount) 张图片")
            enParts.append("\(result.exportedImageCount) images")
        }
        if result.missingImageCount > 0 {
            zhParts.append("\(result.missingImageCount) 张图片缺失")
            enParts.append("\(result.missingImageCount) missing images")
        }

        let zhSummary = zhParts.joined(separator: "、")
        let enSummary = enParts.joined(separator: ", ")

        let zhLocation = result.usedFallbackDirectory
            ? "原目录不可用，已保存到「\(parentFolderName)」。点击在 Finder 中查看。"
            : "已保存到「\(parentFolderName)」。点击在 Finder 中查看。"
        let enLocation = result.usedFallbackDirectory
            ? "Configured folder unavailable; saved to \"\(parentFolderName)\". Click to reveal in Finder."
            : "Saved to \"\(parentFolderName)\". Click to reveal in Finder."

        return L("\(zhSummary)，\(zhLocation)", "\(enSummary). \(enLocation)")
    }
}
