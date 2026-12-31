import OpenHootDesktop
import OpenHootInterface
import SwiftUI

/// Chooses the icon the Dock and the main window show: the default, an owl on a light or dark tile, or sound bars.
struct AppIconSettings: View {
    @AppStorage(AppPreferences.appIconKey) private var saved: String?
    /// The tile the owls show while another icon is chosen.
    @State private var otherTile = AppIconChoice.Tile.light
    /// The one row of sound bars shown until the rest unfold: the row of the last one chosen.
    @State private var firstBars: AppIconChoice.Bars
    @State private var showsAllBars: Bool
    @ReduceMotion private var reduceMotion

    init(showsAllBars: Bool = false) {
        _showsAllBars = State(initialValue: showsAllBars)
        if case .bars(let bars, _) = AppPreferences.appIcon() {
            _firstBars = State(initialValue: bars)
        } else {
            _firstBars = State(initialValue: .wave)
        }
    }

    private var choice: AppIconChoice { AppIconChoice(saved: saved) }
    private var tile: AppIconChoice.Tile {
        if case .owl(_, let tile) = choice { tile } else { otherTile }
    }

    private var owls: [AppIconChoice] {
        [.original] + AppIconChoice.Owl.allCases.map { .owl($0, tile) }
    }

    var body: some View {
        SettingsSection(L10n.text("应用图标", "App icon")) {
            SettingsControlRow(
                L10n.text("猫头鹰", "Owl"),
                description: L10n.text("默认图标只有深色", "The default icon is always dark")
            ) {
                MainSegmentedControl(
                    options: [
                        (.light, L10n.text("浅色", "Light")), (.dark, L10n.text("深色", "Dark")),
                    ],
                    selection: tile
                ) {
                    otherTile = $0
                    if case .owl(let owl, _) = choice { choose(.owl(owl, $0)) }
                }
            }
            HStack(spacing: 0) {
                ForEach(owls, id: \.self) { icon in
                    AppIconButton(choice: icon, selected: icon == choice, named: true) { choose(icon) }
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.bottom, MainTheme.cardInset)
            SettingsDivider()
            SettingsControlRow(
                L10n.text("声波", "Sound bars"),
                description: L10n.text("每个图标自带底色", "Each icon has its own background")
            ) {
                if case .bars = choice {
                    Text(AppIconButton.title(choice)).font(.system(size: 13)).foregroundStyle(MainTheme.muted)
                }
            }
            VStack(spacing: 8) {
                ForEach(AppIconChoice.Bars.allCases.filter { showsAllBars || $0 == firstBars }, id: \.self) { bars in
                    HStack(spacing: 4) {
                        ForEach(AppIconChoice.Look.allCases, id: \.self) { look in
                            let icon = AppIconChoice.bars(bars, look)
                            AppIconButton(choice: icon, selected: icon == choice) { choose(icon) }
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .transition(.opacity)
                }
            }
            MoreIconsButton(open: showsAllBars) {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { showsAllBars.toggle() }
            }
            .padding(.top, MainTheme.controlGap)
            // The button's own height already leaves most of the room a row has under its text.
            .padding(.bottom, MainTheme.controlGap - 5)
        }
    }

    private func choose(_ next: AppIconChoice) {
        // The owls keep the tile they had when another icon is chosen.
        otherTile = tile
        if case .owl(_, let tile) = next { otherTile = tile }
        if case .bars(let bars, _) = next { firstBars = bars }
        saved = next.saved
        AppIcons.apply(next)
    }
}

/// Unfolds the other sound bars above it, or folds them away.
private struct MoreIconsButton: View {
    let open: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(open ? L10n.text("收起", "Less") : L10n.text("更多", "More"))
                    .font(.system(size: 13, weight: .medium))
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(open ? 180 : 0))
            }
            .foregroundStyle(hovering ? MainTheme.text : MainTheme.muted)
            .frame(maxWidth: .infinity).frame(height: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(open ? L10n.text("收起图标", "Show fewer icons") : L10n.text("更多图标", "Show more icons"))
        .accessibilityIdentifier("app-icon.more")
    }
}

struct AppIconButton: View {
    /// Every tile is this size. The artwork adds the standard margin of a Mac icon around it for its shadow.
    static let tile: CGFloat = 64
    private static let corner: CGFloat = 14.5
    /// The clear space between a tile and the thin line around the chosen one.
    private static let gap: CGFloat = 3
    private static let ring: CGFloat = 1.5
    let choice: AppIconChoice
    let selected: Bool
    /// Its name stands below it rather than only in its tooltip.
    var named = false
    let action: () -> Void
    @State private var hovering = false

    static func title(_ choice: AppIconChoice) -> String {
        switch choice {
        case .original: L10n.text("默认", "Default")
        case .owl(.echo, _): "Echo"
        case .owl(.halo, _): "Halo"
        case .owl(.fold, _): "Fold"
        case .owl(.arc, _): "Arc"
        case .bars(let bars, let look): L10n.text("\(title(bars))，\(title(look))", "\(title(bars)), \(title(look))")
        }
    }

    private static func title(_ bars: AppIconChoice.Bars) -> String {
        switch bars {
        case .wave: L10n.text("波形", "Wave")
        case .rise: L10n.text("升起", "Rise")
        case .fade: L10n.text("渐弱", "Fade")
        }
    }

    private static func title(_ look: AppIconChoice.Look) -> String {
        switch look {
        case .white: L10n.text("白色", "white")
        case .cyan: L10n.text("青色", "cyan")
        case .violet: L10n.text("紫色", "violet")
        case .cyanOnWhite: L10n.text("白底青色", "cyan on white")
        case .violetOnWhite: L10n.text("白底紫色", "violet on white")
        case .aquaOnWhite: L10n.text("白底水绿", "aqua on white")
        case .sunsetOnWhite: L10n.text("白底晚霞", "sunset on white")
        }
    }

    /// An owl's white tile would otherwise lose its top edge on the white page.
    private var edged: Bool {
        if case .owl(_, .light) = choice { true } else { false }
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Color.clear
                    .overlay {
                        if let image = AppIcons.image(for: choice) {
                            Image(nsImage: image).resizable().interpolation(.high).scaleEffect(1024 / 824)
                        }
                    }
                    .overlay {
                        if edged {
                            RoundedRectangle(cornerRadius: Self.corner, style: .continuous).strokeBorder(MainTheme.line)
                        }
                    }
                    .frame(width: Self.tile, height: Self.tile)
                    .padding(Self.gap + Self.ring)
                    .overlay {
                        // The tile's own shape, a little larger.
                        RoundedRectangle(cornerRadius: Self.corner + Self.gap + Self.ring, style: .continuous)
                            .strokeBorder(
                                selected ? MainTheme.accent : hovering ? MainTheme.strongLine : .clear,
                                lineWidth: Self.ring)
                    }
                if named {
                    Text(Self.title(choice))
                        .font(.system(size: 13, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? MainTheme.text : MainTheme.muted)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(named ? "" : Self.title(choice))
        .accessibilityLabel(Self.title(choice))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("app-icon.\(choice.saved ?? "original")")
    }
}

/// The mark in the navigation bar: the chosen icon's, without its tile or the Preview badge.
struct BrandMark: View {
    @AppStorage(AppPreferences.appIconKey) private var saved: String?
    private static let original: NSImage =
        DesktopRuntime.brandMarkURL.flatMap { NSImage(contentsOf: $0) } ?? NSApp.applicationIconImage

    var body: some View {
        Image(nsImage: AppIcons.mark(for: AppIconChoice(saved: saved)) ?? Self.original)
            .resizable().interpolation(.high).scaledToFit()
            .frame(width: 26, height: 26).accessibilityHidden(true)
    }
}
