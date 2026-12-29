import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// The pages across the top of the window, under the window buttons.
struct MainTopBar: View {
    static let height: CGFloat = 76
    let model: ActivityOverlayModel
    let state: MainWindowState
    @Environment(AppUpdates.self) private var updates: AppUpdates?

    var body: some View {
        ZStack {
            HStack(spacing: 8) {
                BrandMark(size: 25)
                Text("OpenHoot").font(.system(size: 17, weight: .bold)).tracking(-0.3)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: 24) {
                ForEach(Array(MainSection.allCases.enumerated()), id: \.element) { index, section in
                    MainTopBarItem(
                        section: section, selected: state.selection == section,
                        waiting: section == .tasks ? waiting : 0,
                        updateReady: section == .settings && updates?.readyVersion != nil
                    ) { state.open(section) }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L10n.text("页面", "Pages"))
        }
        .frame(height: 32).padding(.top, 34).padding(.bottom, 10)
        .padding(.horizontal, MainTheme.pageInset)
        .frame(height: Self.height)
    }

    /// Questions wait for the person; tasks that continue on their own are not counted.
    private var waiting: Int { model.tasks.filter { $0.status == .asking }.count }
}

private struct MainTopBarItem: View {
    let section: MainSection
    let selected: Bool
    let waiting: Int
    let updateReady: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                StableWord(title: section.title, selected: selected)
                    .foregroundStyle(selected || hovering ? MainTheme.text : MainTheme.muted)
                if waiting > 0 {
                    Text("\(waiting)").font(.system(size: 11.5, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(.white).padding(.horizontal, 5).frame(minWidth: 18, minHeight: 18)
                        .background(MainTheme.accent, in: Capsule())
                        .accessibilityLabel(L10n.text("\(waiting) 个等你回复", "\(waiting) need your reply"))
                }
                if updateReady {
                    Circle().fill(MainTheme.accent).frame(width: 7, height: 7)
                        .accessibilityLabel(L10n.text("新版本已准备好", "A new version is ready"))
                }
            }
            .frame(height: 32).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("main.\(section.rawValue)")
    }
}
