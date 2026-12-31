import AppKit
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

final class MeetingEndPanel: MeetingPromptPanel {
    enum Action { case keep, stop }
    var action: ((Action) -> Void)?
    var warning: MeetingEnd.Warning { didSet { refresh() } }
    private let clock: () -> TimeInterval
    private var selection: Action? { didSet { refresh() } }

    init(warning: MeetingEnd.Warning, clock: @escaping () -> TimeInterval) {
        self.warning = warning
        self.clock = clock
        super.init()
    }

    private var card: AnyView {
        AnyView(
            MeetingEndCard(
                warning: warning, language: AppPreferences.language(), clock: clock, selection: selection,
                action: { [weak self] in self?.action?($0) }, focus: { [weak self] in self?.makeKey() },
                focusChanged: { [weak self] in self?.accessibleFocus = $0 }))
    }

    func install() { install(card) }
    private func refresh() { host?.rootView = card }

    override func dismiss() {
        action = nil
        super.dismiss()
    }

    override func becomeKey() {
        super.becomeKey()
        selection = .keep
    }

    override func resignKey() {
        super.resignKey()
        selection = nil
    }

    override func cancelOperation(_ sender: Any?) { action?(.keep) }
    override func performClose(_ sender: Any?) { action?(.keep) }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
            return super.keyDown(with: event)
        }
        switch event.keyCode {
        case 53: action?(.keep)
        case 48, 123, 124: selection = selection == .stop ? .keep : .stop
        case 36, 49, 76: if !event.isARepeat { action?(selection ?? .keep) }
        default: super.keyDown(with: event)
        }
    }
}

struct MeetingEndCard: View {
    typealias Action = MeetingEndPanel.Action
    let warning: MeetingEnd.Warning
    let language: AppLanguage
    let clock: () -> TimeInterval
    let selection: Action?
    let action: (Action) -> Void
    let focus: () -> Void
    let focusChanged: (Bool) -> Void
    @AccessibilityFocusState private var focused: Action?

    private func text(_ chinese: String, _ english: String) -> String {
        L10n.text(chinese, english, language: language)
    }

    var body: some View {
        GeometryReader { geometry in
            let narrow = geometry.size.width < 336
            let layout = narrow ? AnyLayout(VStackLayout(spacing: 5)) : AnyLayout(HStackLayout(spacing: 6))
            VStack(spacing: 9) {
                layout {
                    Text(
                        warning.kind == .silence
                            ? text("已 10 分钟没有新转写", "No speech for 10 minutes")
                            : text("会议结束了吗？", "Has the meeting ended?")
                    )
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .foregroundStyle(.white)
                    if !narrow { Spacer(minLength: 0) }
                    TimelineView(.animation(minimumInterval: 0.25, paused: warning.paused)) { _ in
                        let seconds = Int(ceil(warning.remaining(at: clock())))
                        Text(countdown(seconds))
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(Color(white: 0.78))
                    }
                }
                .lineLimit(1).minimumScaleFactor(0.85)
                .contentShape(Rectangle()).onTapGesture(perform: focus)
                HStack(spacing: 8) {
                    button(.keep, text("继续录音", "Keep recording"))
                    button(.stop, text("立即停止", "Stop now"))
                }
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(white: 0.125), in: RoundedRectangle(cornerRadius: 17))
            .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(.white.opacity(0.08), lineWidth: 1.5))
            .padding(8)
            .onChange(of: focused) { focusChanged(focused != nil) }
        }
        .environment(\.colorScheme, .dark)
    }

    private func countdown(_ seconds: Int) -> String {
        if warning.paused { return text("倒计时暂停 · \(seconds) 秒", "Paused · \(seconds)s") }
        if warning.kind == .uncertain { return text("默认继续录音 · \(seconds) 秒", "Keeps recording · \(seconds)s") }
        return text("\(seconds) 秒后停止", "Stopping in \(seconds)s")
    }

    private func button(_ choice: Action, _ label: String) -> some View {
        Button {
            action(choice)
        } label: {
            Text(label).font(.system(size: 13, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(choice == .stop ? Color.black : Color.white)
                .frame(maxWidth: .infinity, minHeight: 32)
                .background(
                    choice == .stop ? Color(white: 0.96) : Color(white: 0.24), in: RoundedRectangle(cornerRadius: 8)
                )
                .overlay {
                    if selection == choice {
                        RoundedRectangle(cornerRadius: 9).stroke(Color.accentColor, lineWidth: 2).padding(-2)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(ReminderButtonStyle())
        .accessibilityIdentifier(choice == .stop ? "meeting-end-stop" : "meeting-end-keep")
        .accessibilityFocused($focused, equals: choice)
    }
}
