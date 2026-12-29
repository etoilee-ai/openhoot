import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// Home's 「完成设置」 (docs/design/desktop/onboarding.md, owner 2026-12-06): the speech model and
/// the permissions as nodes from top to bottom, then what Voice Assistant waits for, which is
/// optional and not counted. Home shows the completion message until the first acknowledgement.
struct HomeSetupCard: View {
    let setup: HomeSetup
    /// How a voice task starts, for the line once everything is set up.
    let gesture: String
    let act: (HomeSetup.Action) -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.bottom, 16)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(setup.items.enumerated()), id: \.offset) { index, item in
                    row(
                        item, last: index == setup.items.count - 1,
                        primary: index == setup.items.firstIndex { $0.action != nil })
                }
            }
            if let needs = setup.assistantNeeds {
                Hairline().padding(.vertical, 16)
                line(ShortcutPurpose.openHootTask.title, needs, primary: false).padding(.leading, 36)
            }
        }
        .padding(EdgeInsets(top: 18, leading: 22, bottom: 22, trailing: 22))
        .background(MainTheme.soft, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("完成设置", "Finish setting up"))
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(
                setup.complete
                    ? L10n.text("都设置好了", "All set") : L10n.text("完成设置", "Finish setting up")
            )
            .font(.system(size: 20, weight: .semibold)).tracking(-0.3)
            Text(
                setup.complete
                    ? setup.assistantNeeds == nil
                        ? L10n.text("\(gesture)，说一件要做的事。", "\(gesture) and say what to do.")
                        : HomeSetup.dictationHint
                    : L10n.text("还差 \(setup.remaining) 项", "\(setup.remaining) left")
            )
            .font(.system(size: 14)).foregroundStyle(MainTheme.muted)
            Spacer(minLength: 8)
            if setup.complete {
                Button(L10n.text("知道了", "Got it"), action: dismiss)
                    .buttonStyle(PageButtonStyle()).accessibilityIdentifier("home.setup.dismiss")
            }
        }
        .frame(minHeight: 34)
    }

    /// A node and its words; the line under a node leads to the next one, black once it is done.
    /// Only the first item that can be acted on has the filled button.
    private func row(_ item: HomeSetup.Item, last: Bool, primary: Bool) -> some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 0) {
                SetupNode(mark: item.mark)
                if !last {
                    Capsule().fill(item.done ? MainTheme.text : MainTheme.strongLine)
                        .frame(width: 2).frame(maxHeight: .infinity).padding(.vertical, 5)
                }
            }
            .frame(width: 22)
            line(item.title, item, primary: primary).padding(.bottom, last ? 0 : 18)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
    }

    private func line(_ name: String, _ item: HomeSetup.Item, primary: Bool) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 14, weight: .semibold)).frame(minHeight: 22)
                Text(item.status).font(.system(size: 14)).lineSpacing(3)
                    .foregroundStyle(item.mark == .problem ? MainTheme.danger : MainTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let action = item.action, let title = item.actionTitle {
                if action == .startModel {
                    Button(L10n.text("选择模型", "Choose model")) { act(.chooseModel) }
                        .buttonStyle(PageButtonStyle()).fixedSize()
                        .accessibilityIdentifier("home.setup.chooseModel")
                }
                Button(title) { act(action) }.buttonStyle(PageButtonStyle(primary: primary))
                    .fixedSize()
                    .accessibilityLabel("\(name) · \(title)")
                    .accessibilityIdentifier(action.identifier)
            }
        }
    }
}

extension HomeSetup.Action {
    /// Tests and automation find the button by it, on the card and on the stage.
    var identifier: String {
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
                    .foregroundStyle(MainTheme.panel)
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
                    .foregroundStyle(MainTheme.panel)
            }
        }
        .frame(width: 22, height: 22)
        .onAppear { turning = true }
        .accessibilityHidden(true)
    }
}
