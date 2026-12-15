import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPageRendering
import OpenHootPresentation
import SwiftUI

extension Font {
    static let connectorBody = Font.system(size: 12)
}

/// Exact dark-theme tokens from the approved Catch Lite prototype.
package enum MainTheme {
    package static let side = color(0x18181b)
    package static let panel = color(0x202023)
    package static let soft = color(0x27272b)
    package static let hover = color(0x26262a)
    package static let active = color(0x2e2e33)
    package static let line = color(0x2e2e33)
    package static let strongLine = color(0x44444b)
    package static let text = color(0xececf0)
    package static let muted = color(0x9a9aa3)
    package static let accent = color(0x91b5ff)
    package static let accentSoft = color(0x272f40)
    package static let running = color(0xf0c55a)
    package static let runningSoft = color(0x3a3120)
    package static let danger = color(0xf29aa5)
    /// The capture stage and its particles, from the approved capture-to-conversation design.
    package static let stage = color(0x0b0b10)
    package static let particle = color(0xe2e2f0)
    package static let particleSpark = color(0x60aaff)
    package static let brandBright = color(0x8fb4ff)
    package static let brandDeep = color(0x6c9cff)
    package static let stop = color(0xff7a7a)
    /// Speakers in order of first appearance; later speakers share `muted`.
    package static let speakers = [
        color(0x8fb4ff), color(0xa4f0d4), color(0xf0a3d0), color(0xf7c59f), color(0x8fd3ff),
    ]

    private static func color(_ value: UInt32) -> Color {
        Color(
            red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255,
            blue: Double(value & 255) / 255)
    }
}

package struct MainButtonStyle: ButtonStyle {
    package var primary = false
    /// The confirming button of a confirmation that deletes or turns something off: red.
    package var destructive = false
    @Environment(\.isEnabled) private var enabled
    package func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12.5, weight: .semibold))
            .padding(.horizontal, 12).frame(height: 30)
            .foregroundStyle(destructive ? Color.white : primary ? MainTheme.side : MainTheme.text)
            .background(
                destructive ? MainTheme.danger : primary ? MainTheme.text : MainTheme.panel,
                in: RoundedRectangle(cornerRadius: 8)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8).strokeBorder(
                    primary || destructive ? .clear : MainTheme.strongLine)
            )
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.7 : 1)
    }
}

/// The capture control on the stage and beside the small sphere: a 44-point pill.
package struct CapturePillStyle: ButtonStyle {
    package func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13)).foregroundStyle(MainTheme.text)
            .padding(.horizontal, 18).frame(height: 44)
            .background {
                Capsule(style: .circular).fill(MainTheme.side.opacity(0.7))
                Capsule(style: .circular).strokeBorder(.white.opacity(0.16))
            }
            .contentShape(Capsule(style: .circular))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// A segmented choice in the system's manner: a track, and a raised thumb that slides to the choice.
package struct MainSegmentedControl<Value: Hashable & Sendable>: View {
    package typealias Option = (value: Value, title: String)
    package let options: [Option]
    package let selection: Value
    package let select: @MainActor (Value) -> Void
    @Namespace private var thumb
    @ReduceMotion private var reduceMotion

    package init(
        options: [Option], selection: Value,
        select: @escaping @MainActor (Value) -> Void
    ) {
        self.options = options
        self.selection = selection
        self.select = select
    }

    // SwiftUI can request a ForEach row on its display-link queue while measuring the toolbar.
    var segmentContent: @Sendable (Option) -> MainSegmentButton {
        { [selection, thumb, select] option in
            MainSegmentButton(title: option.title, selected: option.value == selection, thumb: thumb) {
                select(option.value)
            }
        }
    }

    package var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.value, content: segmentContent)
        }
        .padding(2)
        .background(MainTheme.side, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(MainTheme.line))
        .fixedSize()
        // The choice is confirmed by the core, so the thumb follows the value, not the click.
        .animation(reduceMotion ? nil : .spring(duration: 0.32, bounce: 0.18), value: selection)
    }
}

struct MainSegmentButton: View {
    let title: String
    let selected: Bool
    let thumb: Namespace.ID
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? MainTheme.text : MainTheme.muted)
                .lineLimit(1).padding(.horizontal, 14)
                .frame(maxWidth: .infinity).frame(height: 28)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 7).fill(MainTheme.strongLine)
                            .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                            .matchedGeometryEffect(id: "thumb", in: thumb)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A choice from a short list, as a quiet button that opens a menu: the window's own popup in
/// place of the system's blue one. The menu keeps the system's checkmark on the current choice.
package struct MainMenuPicker<Value: Hashable>: View {
    package struct Option {
        package let value: Value
        package let title: String
        package let enabled: Bool

        package init(_ value: Value, _ title: String, enabled: Bool = true) {
            self.value = value
            self.title = title
            self.enabled = enabled
        }
    }

    package let label: String
    package let options: [Option]
    @Binding package var selection: Value
    package let width: CGFloat

    package init(
        _ label: String, options: [Option], selection: Binding<Value>, width: CGFloat = 200
    ) {
        self.label = label
        self.options = options
        _selection = selection
        self.width = width
    }

    package var body: some View {
        MainMenuButton(title: options.first { $0.value == selection }?.title ?? "", width: width) {
            Picker(label, selection: $selection) {
                ForEach(options, id: \.value) { option in
                    Text(option.title).tag(option.value).disabled(!option.enabled)
                }
            }
            .pickerStyle(.inline).labelsHidden()
        }
        .accessibilityLabel(label)
    }
}

struct MainMenuButton<Content: View>: View {
    let title: String
    var systemImage: String?
    var width: CGFloat = 200
    @ViewBuilder let content: () -> Content

    var body: some View {
        Menu(content: content) {
            HStack(spacing: 8) {
                if let systemImage {
                    Image(systemName: systemImage).accessibilityHidden(true)
                }
                Text(title)
                    .lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold)).foregroundStyle(MainTheme.muted)
            }
        }
        .menuStyle(.button).buttonStyle(MainMenuButtonStyle(width: width)).fixedSize()
    }
}

/// The closed popup: the size and border of a secondary `MainButtonStyle`, with the value in
/// regular weight.
private struct MainMenuButtonStyle: ButtonStyle {
    let width: CGFloat
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12.5)).foregroundStyle(MainTheme.text)
            .padding(.leading, 12).padding(.trailing, 10).frame(width: width, height: 30)
            .background(MainTheme.panel, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(MainTheme.strongLine))
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.7 : 1)
    }
}

package struct MainNavigationStyle: ButtonStyle {
    package let selected: Bool
    @State private var hovering = false
    package func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                selected
                    ? MainTheme.active
                    : (hovering || configuration.isPressed ? MainTheme.hover : .clear),
                in: RoundedRectangle(cornerRadius: 9)
            )
            .onHover { hovering = $0 }
    }
}

package struct MainSwitchStyle: ToggleStyle {
    @Environment(\.isEnabled) private var enabled
    package func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            Capsule().fill(configuration.isOn ? MainTheme.text : MainTheme.strongLine)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle().fill(.white).frame(width: 18, height: 18).padding(3)
                        .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
                }
                .frame(width: 40, height: 24)
        }.buttonStyle(.plain).opacity(enabled ? 1 : 0.45)
            // VoiceOver reads each switch's own label and state, as a standard toggle.
            .accessibilityRepresentation {
                Toggle(isOn: configuration.$isOn) { configuration.label }
            }
    }
}
