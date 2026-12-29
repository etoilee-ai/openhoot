import OpenHootDesktop
import OpenHootInterface
import SwiftUI

/// Chooses the icon the Dock and the sidebar show: the tile's color, then one icon of five.
struct AppIconSettings: View {
    @AppStorage(AppPreferences.appIconKey) private var saved: String?
    /// The tile shown while the default icon, which has none, is chosen.
    @State private var tileBesideDefault = AppIconChoice.Tile.light

    private var choice: AppIconChoice { AppIconChoice(saved: saved) }
    private var tile: AppIconChoice.Tile { choice.style == .original ? tileBesideDefault : choice.tile }

    var body: some View {
        SettingsSection(L10n.text("应用图标", "App icon")) {
            SettingsControlRow(
                L10n.text("底色", "Background"),
                description: L10n.text("默认图标只有深色", "The default icon is always dark")
            ) {
                MainSegmentedControl(
                    options: [
                        (.light, L10n.text("浅色", "Light")), (.dark, L10n.text("深色", "Dark")),
                    ],
                    selection: tile
                ) { choose(choice.style, tile: $0) }
            }
            SettingsDivider()
            HStack(spacing: 0) {
                ForEach(AppIconChoice.Style.allCases, id: \.self) { style in
                    AppIconButton(choice: AppIconChoice(style, tile: tile), selected: style == choice.style) {
                        choose(style, tile: tile)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 20).padding(.top, 24).padding(.bottom, 20)
        }
    }

    private func choose(_ style: AppIconChoice.Style, tile: AppIconChoice.Tile) {
        let next = AppIconChoice(style, tile: tile)
        tileBesideDefault = tile
        saved = next.saved
        AppIcons.apply(next)
    }
}

struct AppIconButton: View {
    /// The tile as drawn. The artwork adds the standard margin of a Mac icon around it for its shadow.
    static let tile: CGFloat = 76
    private static let artwork = tile * 1024 / 824
    let choice: AppIconChoice
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    static func title(_ style: AppIconChoice.Style) -> String {
        switch style {
        case .original: L10n.text("默认", "Default")
        case .echo: "Echo"
        case .halo: "Halo"
        case .fold: "Fold"
        case .arc: "Arc"
        }
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 12) {
                Group {
                    if let image = AppIcons.image(for: choice) {
                        Image(nsImage: image).resizable().interpolation(.high)
                            .frame(width: Self.artwork, height: Self.artwork)
                    }
                }
                .frame(width: Self.tile, height: Self.tile)
                // A white tile would otherwise lose its top edge on the white card.
                .overlay {
                    if choice.style != .original && choice.tile == .light {
                        RoundedRectangle(cornerRadius: 17, style: .continuous).strokeBorder(MainTheme.line)
                    }
                }
                .padding(7)
                .overlay {
                    RoundedRectangle(cornerRadius: 25, style: .continuous)
                        .strokeBorder(
                            selected ? MainTheme.text : hovering ? MainTheme.strongLine : .clear, lineWidth: 2)
                }
                Text(Self.title(choice.style))
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? MainTheme.text : MainTheme.muted)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("app-icon.\(choice.style.rawValue)")
    }
}

/// The owl at the top of the sidebar: the chosen icon's, without its tile or the Preview badge.
struct SidebarBrandMark: View {
    @AppStorage(AppPreferences.appIconKey) private var saved: String?
    private static let original: NSImage =
        DesktopRuntime.brandMarkURL.flatMap { NSImage(contentsOf: $0) } ?? NSApp.applicationIconImage

    var body: some View {
        Image(nsImage: AppIcons.mark(for: AppIconChoice(saved: saved)) ?? Self.original)
            .resizable().interpolation(.high).scaledToFit()
            .frame(width: 28, height: 28).accessibilityHidden(true)
    }
}
