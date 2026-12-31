import AppKit
import OpenHootInterface

/// Only the opted-in local Preview has a manager. Read its snapshot when the menu opens.
@MainActor final class LocalPreviewMenu: NSObject, NSMenuDelegate {
    private struct Snapshot: Decodable {
        struct Feature: Decodable {
            let branch: String
            let title: String?
            let sha: String
            let state: String
        }
        let build: Int
        let updated: String
        let phase: String
        let features: [Feature]
        let canRollback: Bool
    }

    private struct Request: Encodable {
        let action: String
        var branch: String?
    }

    private let directory: URL
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

    init(directory: URL) {
        self.directory = directory
        super.init()
        let label = L10n.text("OpenHoot 本地体验版", "OpenHoot Local Preview")
        if let image = NSImage(systemSymbolName: "arrow.triangle.merge", accessibilityDescription: label) {
            item.button?.image = image
        } else {
            item.button?.title = "Preview"
        }
        item.button?.toolTip = label
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        do {
            let data = try Data(contentsOf: directory.appendingPathComponent("status.json"))
            let status = try JSONDecoder().decode(Snapshot.self, from: data)
            menu.addItem(.sectionHeader(title: "OpenHoot Preview · #\(status.build)"))
            let date = try? Date(status.updated, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
            let time = date?.formatted(date: .abbreviated, time: .shortened) ?? status.updated
            menu.addItem(withTitle: "\(label(status.phase)) · \(time)", action: nil, keyEquivalent: "")
            menu.addItem(.separator())
            for feature in status.features {
                let name = feature.title.flatMap { $0.isEmpty ? nil : $0 } ?? feature.branch
                let shortName = name.count > 48 ? String(name.prefix(47)) + "…" : name
                let row = menu.addItem(
                    withTitle: "\(shortName) · \(label(feature.state))", action: nil, keyEquivalent: "")
                row.toolTip = name
                let details = NSMenu()
                details.addItem(
                    withTitle: "\(feature.branch) · \(feature.sha.prefix(8))", action: nil, keyEquivalent: "")
                add(
                    .init(action: "remove", branch: feature.branch), L10n.text("从体验版移除", "Remove from Preview"),
                    to: details)
                row.submenu = details
            }
            if !status.features.isEmpty { menu.addItem(.separator()) }
            add(.init(action: "rebuild"), L10n.text("立即重新构建", "Rebuild Now"), to: menu)
            if status.canRollback {
                add(.init(action: "rollback"), L10n.text("回退到上一版", "Roll Back to Previous Build"), to: menu)
            }
        } catch {
            let message = L10n.text("无法读取体验版状态", "Preview status unavailable")
            menu.addItem(withTitle: message, action: nil, keyEquivalent: "").toolTip = error.localizedDescription
        }
        let log = L10n.text("打开构建日志", "Open Build Log")
        menu.addItem(withTitle: log, action: #selector(openLog), keyEquivalent: "").target = self
    }

    private func label(_ state: String) -> String {
        switch state {
        case "idle": L10n.text("已更新", "Up to date")
        case "live": L10n.text("已集成", "Included")
        case "queued": L10n.text("排队中", "Queued")
        case "building": L10n.text("构建中", "Building")
        case "waiting": L10n.text("等待空闲后重启", "Waiting for idle restart")
        case "failed": L10n.text("更新失败", "Update failed")
        case "conflict": L10n.text("合并冲突", "Merge conflict")
        case "paused": L10n.text("已暂停", "Paused")
        default: state
        }
    }

    private func add(_ request: Request, _ title: String, to menu: NSMenu) {
        let command = menu.addItem(withTitle: title, action: #selector(sendRequest), keyEquivalent: "")
        command.target = self
        command.representedObject = request
    }

    @objc private func sendRequest(_ sender: NSMenuItem) {
        guard let request = sender.representedObject as? Request else { return }
        do {
            let file = directory.appendingPathComponent("request-\(UUID().uuidString).json")
            try JSONEncoder().encode(request).write(to: file, options: .atomic)
        } catch {
            NSApp.presentError(error)
        }
    }

    @objc private func openLog() {
        NSWorkspace.shared.open(directory.appendingPathComponent("build.log"))
    }
}
