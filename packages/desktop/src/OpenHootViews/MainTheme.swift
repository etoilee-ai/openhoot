import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPageRendering
import OpenHootPresentation
import SwiftUI

extension Font {
    static let connectorBody = Font.system(size: 12)
}

/// Light surfaces and controls for the main window: black, white and neutral greys, with one muted
/// blue kept for the particles, links and what waits for the person. The island uses its own dark palette.
package enum MainTheme {
    package static let side = color(0xf3f4f6)
    package static let panel = Color.white
    package static let soft = color(0xf3f4f6)
    package static let hover = color(0xeceef1)
    package static let active = color(0xe4e6ea)
    package static let line = color(0xe4e6ea)
    package static let strongLine = color(0xc9cdd4)
    package static let text = color(0x111214)
    package static let primaryButton = color(0x111214)
    package static let done = Color(red: 0.02, green: 0.44, blue: 0.26)
    package static let muted = color(0x5c6370)
    package static let accent = color(0x4a679f)
    package static let accentSoft = color(0xedf1f7)
    package static let running = color(0x885000)
    package static let runningSoft = color(0xfff2d8)
    package static let danger = color(0xb52437)
    package static let stage = color(0xf5f7fa)
    package static let particle = color(0x4e6189)
    package static let particleSpark = color(0x7f95bd)
    package static let brandBright = color(0x4a679f)
    package static let brandDeep = color(0x7f95bd)
    package static let stop = color(0xc92837)
    /// From the sides of a page to its content, on every page.
    package static let pageInset: CGFloat = 38
    package static let speakers = [
        color(0x4a679f), color(0x097054), color(0xa32b67), color(0x935014), color(0x116491),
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
            .padding(.horizontal, 14).frame(height: 30)
            .foregroundStyle(destructive ? Color.white : primary ? MainTheme.side : MainTheme.text)
            .background(
                destructive ? MainTheme.danger : primary ? MainTheme.primaryButton : MainTheme.panel,
                in: Capsule(style: .circular)
            )
            .overlay(
                Capsule(style: .circular).strokeBorder(
                    primary || destructive ? .clear : MainTheme.strongLine)
            )
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.7 : 1)
    }
}

/// The capture control on the stage and beside the small sphere: a 44-point pill. A shortcut's line
/// uses a lower one, as high as its keys.
package struct CapturePillStyle: ButtonStyle {
    var height: CGFloat = 44
    var inset: CGFloat = 20
    package func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .medium)).foregroundStyle(MainTheme.text)
            .padding(.horizontal, inset).frame(height: height)
            .background {
                Capsule(style: .circular).fill(MainTheme.panel)
                Capsule(style: .circular).strokeBorder(MainTheme.strongLine)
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
                        RoundedRectangle(cornerRadius: 7).fill(MainTheme.panel)
                            .shadow(color: .black.opacity(0.14), radius: 2, y: 1)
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
            .background(MainTheme.panel, in: Capsule(style: .circular))
            .overlay(Capsule(style: .circular).strokeBorder(MainTheme.strongLine))
            .contentShape(Capsule(style: .circular))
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
