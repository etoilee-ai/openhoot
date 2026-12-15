import AppKit
import Foundation
import OpenHootInterface

/// Resolves Markdown destinations before handing local files to Launch Services.
package enum TaskResultLink {
    package enum Destination: Equatable {
        case system
        case fragment
        case local(URL)
    }

    package enum Failure: AppTextError, Equatable {
        case invalidPath
        case missingTaskFolder
        case notFound(String)
        case cannotOpen(String)

        package var message: AppText {
            switch self {
            case .invalidPath:
                AppText("无法解析文件路径。请检查链接。", "Cannot resolve the file path. Check the link.")
            case .missingTaskFolder:
                AppText(
                    "找不到任务文件夹，无法打开相对路径。请使用完整文件路径。",
                    "The task folder is unavailable. Use an absolute file path.")
            case .notFound(let path):
                AppText("文件不存在，请检查路径：\n\(path)", "File not found. Check the path:\n\(path)")
            case .cannotOpen(let path):
                AppText(
                    "无法打开文件。请在 Finder 中检查访问权限和默认应用：\n\(path)",
                    "Cannot open the file. Check its permissions and default app in Finder:\n\(path)"
                )
            }
        }
    }

    package static func destination(for link: URL, relativeTo baseDirectory: URL?) throws
        -> Destination
    {
        if let scheme = link.scheme, scheme.lowercased() != "file" { return .system }
        guard let components = URLComponents(url: link, resolvingAgainstBaseURL: false) else {
            throw Failure.invalidPath
        }
        if link.scheme == nil, components.host == nil, components.percentEncodedPath.isEmpty,
            components.query == nil, components.fragment != nil
        {
            return .fragment
        }
        guard
            components.host == nil || components.host == ""
                || components.host?.lowercased() == "localhost",
            let path = components.percentEncodedPath.removingPercentEncoding,
            !path.isEmpty, !path.contains("\0")
        else { throw Failure.invalidPath }

        let file: URL
        if path.hasPrefix("/") {
            file = URL(fileURLWithPath: path)
        } else {
            // A relative file: URL has no reliable filesystem meaning. Only bare paths use the task base.
            guard link.scheme == nil, components.host == nil else { throw Failure.invalidPath }
            guard let baseDirectory, baseDirectory.isFileURL else {
                throw Failure.missingTaskFolder
            }
            file = baseDirectory.appendingPathComponent(path)
        }
        return .local(file.standardizedFileURL)
    }

    @MainActor
    package static func openLocal(
        _ url: URL,
        openFile: (URL) async throws -> Void = { url in
            _ = try await NSWorkspace.shared.open(
                url, configuration: NSWorkspace.OpenConfiguration())
        },
        revealDirectory: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    ) async throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw Failure.notFound(url.path)
        }
        if isDirectory.boolValue {
            revealDirectory(url)
        } else {
            do {
                try await openFile(url)
            } catch {
                throw Failure.cannotOpen(url.path)
            }
        }
    }
}
