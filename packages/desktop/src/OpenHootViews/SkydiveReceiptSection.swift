import Foundation
import OpenHootInterface
import SwiftUI

/// Render only the redacted string already held by the chat entry. Raw view
/// and Copy use that very same string, never the transport payload.
struct SkydiveReceiptSection: View {
    let title: String
    let value: String?
    var note: String?
    let placeholder: String
    let copyTitle: String
    let id: String
    @State private var raw = false

    var body: some View {
        let fields = value.flatMap(SkydiveReceiptFields.init)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(verbatim: title).font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 4)
                if let value {
                    if fields != nil {
                        Button(raw ? L10n.text("分组", "Fields") : L10n.text("原文", "Source")) { raw.toggle() }
                            .font(.system(size: 12, weight: .medium)).buttonStyle(.plain)
                            .foregroundStyle(MainTheme.accent)
                            .accessibilityIdentifier("skydive.chat.\(id).source")
                    }
                    CopyTextButton(text: value, title: copyTitle, compact: true)
                        .accessibilityIdentifier("skydive.chat.\(id).copy")
                }
            }
            if let note, !note.contains("\n"), note != value {
                Text(verbatim: note).font(.callout).foregroundStyle(MainTheme.muted).textSelection(.enabled)
            }
            if let value {
                Group {
                    if let fields, !raw {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(fields.groups.indices, id: \.self) { index in
                                if index != 0 { Divider() }
                                group(fields.groups[index])
                            }
                        }
                    } else {
                        Text(verbatim: value).lineSpacing(3)
                            .font(raw ? .system(size: 12, design: .monospaced) : .body)
                            .fixedSize(horizontal: false, vertical: true).padding(12)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                .background(MainTheme.side, in: RoundedRectangle(cornerRadius: 9))
                .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(MainTheme.line) }
                .accessibilityIdentifier("skydive.chat.\(id).text")
            } else {
                Text(verbatim: placeholder).foregroundStyle(MainTheme.muted).textSelection(.enabled)
            }
        }
    }

    private func group(_ group: SkydiveReceiptFields.Group) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if let title = group.title {
                Text(verbatim: title).font(.system(size: 12, weight: .semibold)).foregroundStyle(MainTheme.accent)
            }
            ForEach(group.fields.indices, id: \.self) { index in
                let field = group.fields[index]
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(verbatim: field.name).foregroundStyle(MainTheme.muted)
                        .frame(width: 122, alignment: .leading)
                    Text(verbatim: field.value).frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.system(size: 12, design: .monospaced)).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
    }
}

/// Limit nesting to a single header per group. Keep coordinates and other
/// short arrays together and preserve the order of batch steps.
struct SkydiveReceiptFields {
    struct Group {
        var title: String?
        var fields: [(name: String, value: String)]
    }
    let groups: [Group]

    init?(_ value: String) {
        guard value.utf8.count <= 4096, let json = try? JSONSerialization.jsonObject(with: Data(value.utf8))
        else { return nil }
        var sections = [Group]()
        if var object = json as? [String: Any] {
            for key in object.keys.sorted() {
                if let fields = object[key] as? [String: Any], !fields.isEmpty {
                    sections.append(Group(title: key, fields: Self.rows(fields)))
                } else if key == "commands_json", let commands = object[key] as? [[String: Any]],
                    !commands.isEmpty
                {
                    sections += Self.steps(commands)
                } else if key == "results", let results = object[key] as? [[Any]], !results.isEmpty,
                    results.allSatisfy({ (3...4).contains($0.count) && $0[1] is String })
                {
                    sections += results.enumerated().map { index, row in
                        var fields = [("delivery", Self.display(row[2]))]
                        if row.count == 4 { fields.append(("error", Self.display(row[3]))) }
                        return Group(title: "#\(index + 1)  " + Self.display(row[1]), fields: fields)
                    }
                } else {
                    continue
                }
                object.removeValue(forKey: key)
            }
            if !object.isEmpty { sections.insert(Group(fields: Self.rows(object)), at: 0) }
        } else if let list = json as? [[String: Any]] {
            sections = list.enumerated().map { Group(title: "#\($0.offset + 1)", fields: Self.rows($0.element)) }
        }
        guard !sections.isEmpty, sections.count <= 64, sections.reduce(0, { $0 + $1.fields.count }) <= 128 else {
            return nil
        }
        groups = sections
    }

    private static func steps(_ commands: [[String: Any]]) -> [Group] {
        commands.enumerated().map { index, item in
            var step = item
            var title = "#\(index + 1)"
            if let command = step["command"] as? String {
                title += "  " + command
                step.removeValue(forKey: "command")
            }
            let arguments = step["args"] as? [String: Any]
            if arguments != nil { step.removeValue(forKey: "args") }
            return Group(title: title, fields: rows(step) + rows(arguments ?? [:]))
        }
    }

    private static func rows(_ object: [String: Any]) -> [(name: String, value: String)] {
        object.sorted { $0.key < $1.key }.map { ($0.key, display($0.value)) }
    }

    private static func display(_ value: Any) -> String {
        if let text = value as? String { return text.isEmpty ? "\"\"" : text }
        guard
            let bytes = try? JSONSerialization.data(
                withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes])
        else { return "…" }
        return String(decoding: bytes, as: UTF8.self)
    }
}
