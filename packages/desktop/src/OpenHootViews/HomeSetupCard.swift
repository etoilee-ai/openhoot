import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// Home's 「完成设置」 (docs/design/desktop/onboarding.md, owner 2026-12-06): the speech model and
/// the permissions, one line each under the page's title. The optional AI subscription is offered on
/// Voice Assistant's own card instead. Home shows the completion message until the first
/// acknowledgement.
struct HomeSetupCard: View {
    let setup: HomeSetup
    /// How a voice task starts, for the line once everything is set up.
    let gesture: String
    let act: (HomeSetup.Action) -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(setup.items.enumerated()), id: \.offset) { index, item in
                row(item, primary: index == setup.items.firstIndex { $0.action != nil })
            }
            if setup.complete { completion }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("完成设置", "Finish setting up"))
    }

    private var completion: some View {
        HStack(spacing: 20) {
            Text(
                setup.assistantNeeds == nil
                    ? L10n.text("\(gesture)，说一件要做的事。", "\(gesture) and say what to do.")
                    : HomeSetup.dictationHint
            )
            .font(.system(size: 14)).foregroundStyle(MainTheme.muted)
            Spacer(minLength: 0)
            Button(L10n.text("知道了", "Got it"), action: dismiss)
                .buttonStyle(MainButtonStyle(primary: true, large: true))
                .accessibilityIdentifier("home.setup.dismiss")
        }
        .padding(.top, 20)
    }

    /// Only the first item that can be acted on has the filled button.
    private func row(_ item: HomeSetup.Item, primary: Bool) -> some View {
        HStack(spacing: MainTheme.rowInset) {
            SetupNode(mark: item.mark)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).font(.system(size: 16, weight: .semibold)).frame(minHeight: 22)
                Text(item.status).font(.system(size: 14)).lineSpacing(3)
                    .foregroundStyle(item.mark == .problem ? MainTheme.danger : MainTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let action = item.action, let title = item.actionTitle {
                HStack(spacing: MainTheme.controlGap) {
                    if action == .startModel {
                        Button(L10n.text("选择模型", "Choose model")) { act(.chooseModel) }
                            .buttonStyle(MainButtonStyle(large: true)).fixedSize()
                            .accessibilityIdentifier("home.setup.chooseModel")
                    }
                    Button(title) { act(action) }.buttonStyle(MainButtonStyle(primary: primary, large: true))
                        .fixedSize()
                        .accessibilityLabel("\(item.title) · \(title)")
                        .accessibilityIdentifier(action.identifier)
                }
            }
        }
        .padding(.vertical, MainTheme.rowInset).frame(minHeight: 80)
        .overlay(alignment: .bottom) {
            Rectangle().fill(MainTheme.line).frame(height: 1).accessibilityHidden(true)
        }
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

extension HomeSetup {
    /// What works without an AI subscription.
    static var dictationHint: String {
        L10n.text("点一下任意输入框，就可以开始语音输入", "Click in any text field and start dictating")
    }
}

/// A setup item's node: a black check, an empty ring, a ring filling as it downloads, or a red !.
struct SetupNode: View {
    let mark: HomeSetup.Mark
    @State private var turning = false
    @ReduceMotion private var reduceMotion

    var body: some View {
        ZStack {
            switch mark {
            case .done:
                Circle().fill(MainTheme.text)
                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                    .foregroundStyle(MainTheme.side)
            case .todo:
                Circle().strokeBorder(MainTheme.strongLine, lineWidth: 2)
            case .busy(let fraction):
                Circle().fill(MainTheme.panel)
                Circle().inset(by: 1.3).stroke(MainTheme.strongLine, lineWidth: 2.6)
                Circle().inset(by: 1.3)
                    .trim(from: 0, to: max(0.02, min(1, fraction ?? 0.25)))
                    .stroke(MainTheme.text, style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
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
