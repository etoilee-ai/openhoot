import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// Home's 「完成设置」 (docs/design/desktop/onboarding.md, owner 2026-12-06): the speech model, the
/// permissions and the AI subscription as nodes from top to bottom. Home shows the
/// completion message until the first acknowledgement.
struct HomeSetupCard: View {
    let setup: HomeSetup
    /// How a voice task starts, for the line once everything is set up.
    let gesture: String
    let act: (HomeSetup.Action) -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.horizontal, 18).padding(.bottom, 14)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(setup.items.enumerated()), id: \.offset) { index, item in
                    row(item, last: index == setup.items.count - 1)
                }
            }
            .padding(.horizontal, 18)
        }
        .padding(.top, 14).padding(.bottom, 16)
        .mainCard()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("完成设置", "Finish setting up"))
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(
                setup.complete
                    ? L10n.text("都设置好了", "All set") : L10n.text("完成设置", "Finish setting up")
            )
            .font(.system(size: 14.5, weight: .semibold))
            Text(
                setup.complete
                    ? L10n.text("\(gesture)，说一件要做的事。", "\(gesture) and say what to do.")
                    : L10n.text("还差 \(setup.remaining) 项", "\(setup.remaining) left")
            )
            .font(.system(size: 12.5)).foregroundStyle(MainTheme.muted)
            Spacer(minLength: 8)
            if setup.complete {
                Button(L10n.text("知道了", "Got it"), action: dismiss)
                    .buttonStyle(MainButtonStyle()).accessibilityIdentifier("home.setup.dismiss")
            }
        }
        .frame(minHeight: 30)
    }

    /// A node and its words; the line under a node leads to the next one, blue once it is done.
    private func row(_ item: HomeSetup.Item, last: Bool) -> some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 0) {
                SetupNode(mark: item.mark)
                if !last {
                    Capsule().fill(item.done ? MainTheme.accent : MainTheme.strongLine)
                        .frame(width: 2).frame(maxHeight: .infinity).padding(.vertical, 5)
                }
            }
            .frame(width: 22)
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title).font(.system(size: 14, weight: .semibold))
                        .frame(minHeight: 22)
                    Text(item.status).font(.system(size: 12.5)).lineSpacing(3)
                        .foregroundStyle(item.mark == .problem ? MainTheme.danger : MainTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let action = item.action, let title = item.actionTitle {
                    if action == .startModel {
                        Button(L10n.text("选择模型", "Choose model")) { act(.chooseModel) }
                            .buttonStyle(MainButtonStyle()).fixedSize()
                            .accessibilityIdentifier("home.setup.chooseModel")
                    }
                    Button(title) { act(action) }.buttonStyle(MainButtonStyle(primary: true))
                        .fixedSize()
                        .accessibilityLabel("\(item.title) · \(title)")
                        .accessibilityIdentifier(action.identifier)
                }
            }
            .padding(.bottom, last ? 0 : 18)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
    }
}

extension HomeSetup.Action {
    fileprivate var identifier: String {
        switch self {
        case .startModel, .chooseModel: "home.setup.models"
        case .allowPermissions, .reopen: "home.setup.permissions"
        case .connect, .signIn: "home.setup.subscription"
        }
    }
}

/// A setup item's node: a blue check, an empty ring, a ring filling as it downloads, or a red !.
struct SetupNode: View {
    let mark: HomeSetup.Mark
    @State private var turning = false
    @ReduceMotion private var reduceMotion

    var body: some View {
        ZStack {
            switch mark {
            case .done:
                Circle().fill(MainTheme.accent)
                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                    .foregroundStyle(MainTheme.side)
            case .todo:
                Circle().strokeBorder(MainTheme.strongLine, lineWidth: 2)
            case .busy(let fraction):
                Circle().fill(MainTheme.panel)
                Circle().inset(by: 1.3).stroke(MainTheme.strongLine, lineWidth: 2.6)
                Circle().inset(by: 1.3)
                    .trim(from: 0, to: max(0.02, min(1, fraction ?? 0.25)))
                    .stroke(MainTheme.accent, style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
                    .rotationEffect(.degrees(-90 + (fraction == nil && turning ? 360 : 0)))
                    .animation(
                        fraction == nil && !reduceMotion
                            ? .linear(duration: 1.2).repeatForever(autoreverses: false) : .default,
                        value: turning)
            case .problem:
                Circle().fill(MainTheme.danger)
                Text(verbatim: "!").font(.system(size: 13, weight: .bold))
                    .foregroundStyle(MainTheme.side)
            }
        }
        .frame(width: 22, height: 22)
        .onAppear { turning = true }
        .accessibilityHidden(true)
    }
}
