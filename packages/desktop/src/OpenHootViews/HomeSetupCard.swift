import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// Home keeps a deferred subscription available until Voice Assistant is connected.
struct HomeSetupCard: View {
    let setup: HomeSetup
    let stageHeight: CGFloat
    /// How a voice task starts, for the line once everything is set up.
    let gesture: String
    let act: (HomeSetup.Action) -> Void
    let dismiss: () -> Void

    /// Keep room above and below the steps, including the one-time completion button.
    private var rowHeight: CGFloat {
        let rows = setup.items.count + (setup.complete ? 1 : 0)
        return min(76, (stageHeight - 2 * MainTheme.rowInset) / CGFloat(rows))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Grid(alignment: .leading, horizontalSpacing: MainTheme.rowInset, verticalSpacing: 0) {
                ForEach(Array(setup.items.enumerated()), id: \.offset) { index, item in
                    if index > 0 {
                        Rectangle().fill(MainTheme.line).frame(height: 1)
                            .gridCellUnsizedAxes(.horizontal).accessibilityHidden(true)
                    }
                    row(item, primary: index == setup.items.firstIndex { $0.action != nil })
                }
            }
            if setup.complete { completion }
        }
        .frame(minHeight: stageHeight)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("完成设置", "Finish setting up"))
    }

    private var completion: some View {
        HStack(spacing: 20) {
            Text(L10n.text("\(gesture)，说一件要做的事。", "\(gesture) and say what to do."))
                .font(.system(size: 14)).foregroundStyle(MainTheme.muted)
            Spacer(minLength: 0)
            Button(L10n.text("知道了", "Got it"), action: dismiss)
                .buttonStyle(MainButtonStyle(primary: true, large: true))
                .accessibilityIdentifier("home.setup.dismiss")
        }
        .frame(minHeight: rowHeight)
    }

    /// Only the first item that can be acted on has the filled button.
    private func row(_ item: HomeSetup.Item, primary: Bool) -> some View {
        GridRow {
            SetupNode(mark: item.mark).frame(minHeight: rowHeight)
            Text(item.title).font(.system(size: 16, weight: .semibold)).fixedSize()
            Text(item.status).font(.system(size: 14)).lineSpacing(3)
                .foregroundStyle(item.mark == .problem ? MainTheme.danger : MainTheme.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, MainTheme.rowInset)
                .padding(.vertical, 6)
            if let action = item.action, let title = item.actionTitle {
                Button(title) { act(action) }.buttonStyle(MainButtonStyle(primary: primary, large: true))
                    .fixedSize()
                    .gridColumnAlignment(.trailing)
                    .accessibilityLabel("\(item.title) · \(title)")
                    .accessibilityIdentifier(action.identifier)
            }
        }
    }
}

extension HomeSetup.Action {
    fileprivate var identifier: String {
        switch self {
        case .startModel, .modelSettings: "home.setup.models"
        case .allowPermissions, .reopen: "home.setup.permissions"
        case .connect, .signIn: "home.setup.subscription"
        }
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
