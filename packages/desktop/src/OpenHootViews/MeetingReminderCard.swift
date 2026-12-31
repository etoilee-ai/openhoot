import AppKit
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

struct MeetingReminderCard: View {
    enum Action { case start, close, menu, snooze, settings, focus }

    let offer: MeetingReminder.Offer
    let icon: NSImage?
    let language: AppLanguage
    let agent: ExecutorsSnapshot.ID?
    let action: (Action) -> Void
    let focusChanged: (Bool) -> Void
    @AccessibilityFocusState private var accessibilityFocus: Action?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func text(_ chinese: String, _ english: String) -> String {
        L10n.text(chinese, english, language: language)
    }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width - 16
            let stacked = width < 320
            let compact = width < 380
            let compactStatus = agent != nil && (stacked ? width < 216 : compact)
            let layout =
                stacked ? AnyLayout(VStackLayout(spacing: compactStatus ? 6 : 10)) : AnyLayout(HStackLayout(spacing: 8))
            layout {
                status(compact: compactStatus)
                    .contentShape(Rectangle()).onTapGesture { action(.focus) }
                controls.frame(width: compact && !stacked ? 156 : min(172, width - 28), height: 42)
            }
            .padding(.leading, compact ? 12 : 16)
            .padding(.trailing, compact ? 10 : 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(white: 0.125), in: RoundedRectangle(cornerRadius: 17))
            .overlay {
                RoundedRectangle(cornerRadius: 17).strokeBorder(.white.opacity(0.08), lineWidth: 1.5)
            }
            .overlay(alignment: .topLeading) {
                if offer.paused {
                    Button {
                        action(.close)
                    } label: {
                        Image(systemName: "xmark").font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.white.opacity(0.72))
                            .frame(width: 24, height: 24)
                            .background(Color(white: 0.105), in: Circle())
                            .overlay(Circle().strokeBorder(.white.opacity(0.12)))
                            .contentShape(Circle())
                    }
                    .buttonStyle(ReminderButtonStyle())
                    .accessibilityLabel(text("关闭提醒", "Dismiss reminder"))
                    .accessibilityIdentifier("meeting-reminder-close")
                    .accessibilityFocused($accessibilityFocus, equals: .close)
                    .offset(x: -7, y: -8)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: offer.paused)
            .padding(8)
            .onChange(of: accessibilityFocus) { focusChanged(accessibilityFocus != nil) }
        }
        .environment(\.colorScheme, .dark)
    }

    private func status(compact: Bool) -> some View {
        HStack(spacing: compact ? 6 : 10) {
            Group {
                if let icon {
                    Image(nsImage: icon).resizable().interpolation(.high)
                        .scaledToFill().scaleEffect(1.22).clipShape(Circle())
                } else {
                    ZStack {
                        Circle().fill(.blue)
                        Image(systemName: "video.fill").font(.system(size: 15.4)).foregroundStyle(.white)
                    }
                }
            }
            .frame(width: 28, height: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: agent == nil ? 5 : 3) {
                Text(text("检测到会议", "Meeting detected"))
                    .font(.system(size: 14, design: .rounded)).foregroundStyle(.white)
                    .lineLimit(1).minimumScaleFactor(0.8)
                HStack(alignment: agent == nil ? .center : .top, spacing: 5) {
                    if !compact {
                        Circle().fill(Color(red: 0.07, green: 0.76, blue: 0.54))
                            .frame(width: 6, height: 6).padding(.top, agent == nil ? 0 : 4).accessibilityHidden(true)
                    }
                    if let agent {
                        let name = AgentSetup.name(agent)
                        Text(text("\(name) 可能\n将会议文字发往云端", "\(name) may send meeting text to the cloud."))
                            .font(.system(size: compact ? 11 : 12, design: .rounded))
                            .foregroundStyle(Color(white: 0.78))
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(text("现在", "Now")).font(.system(size: 12, design: .rounded))
                            .foregroundStyle(Color(white: 0.6))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("meeting-reminder-status")
    }

    private static let owl = DesktopRuntime.brandMarkURL.flatMap { NSImage(contentsOf: $0) }

    private var startHelp: String {
        let consent = text("请先征得所有参会者同意。", "Get everyone’s consent before recording.")
        guard let agent else { return consent }
        let name = AgentSetup.name(agent)
        return text(
            "\(consent)停止后，\(name) 可能将会议文字发往云端生成标题或摘要。",
            "\(consent) After you stop, \(name) may send meeting text to the cloud.")
    }

    private var controls: some View {
        let title = text("开始会议", "Start Meeting")
        let help = startHelp
        let shape = RoundedRectangle(cornerRadius: 8)
        return HStack(spacing: 0) {
            Button {
                action(.start)
            } label: {
                HStack(spacing: 8) {
                    Group {
                        if let owl = Self.owl {
                            Image(nsImage: owl).renderingMode(.template).resizable().scaledToFit().padding(3)
                        } else {
                            Image(systemName: "waveform")
                        }
                    }
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(Color(white: 0.1), in: RoundedRectangle(cornerRadius: 5))
                    .accessibilityHidden(true)
                    Text(title).font(.system(size: 12, weight: .semibold, design: .rounded))
                        .lineLimit(1).minimumScaleFactor(0.85)
                }
                .padding(.leading, 9)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .background { countdown }
            .help(help)
            .accessibilityLabel(title)
            .accessibilityHint(help)
            .accessibilityIdentifier("meeting-reminder-start")
            .accessibilityFocused($accessibilityFocus, equals: .start)
            Rectangle().fill(.black.opacity(0.22)).frame(width: 1)
            Button {
                action(.menu)
            } label: {
                Image(systemName: "chevron.up").font(.system(size: 11, weight: .bold))
                    .frame(width: 29).frame(maxHeight: .infinity).contentShape(Rectangle())
            }
            .accessibilityLabel(text("会议提醒选项", "Meeting reminder options"))
            .accessibilityIdentifier("meeting-reminder-menu")
            .accessibilityFocused($accessibilityFocus, equals: .menu)
        }
        .foregroundStyle(Color(white: 0.1))
        .buttonStyle(ReminderButtonStyle())
        .background(Color(.sRGB, red: 1, green: 254 / 255, blue: 239 / 255))
        .clipShape(shape)
        .overlay(shape.strokeBorder(.black.opacity(0.12)).allowsHitTesting(false))
    }

    private var countdown: some View {
        TimelineView(.animation(minimumInterval: reduceMotion ? 1 : 1 / 30, paused: offer.paused)) { _ in
            let remaining = offer.remaining(at: ProcessInfo.processInfo.systemUptime)
            let elapsed = 1 - remaining / MeetingReminder.Offer.duration
            Canvas { context, size in
                let edge = max(0, size.width - 2) * elapsed
                context.fill(
                    Path(CGRect(x: 0, y: 0, width: edge, height: size.height)),
                    with: .color(Color(.sRGB, red: 242 / 255, green: 241 / 255, blue: 211 / 255)))
                context.fill(
                    Path(CGRect(x: edge, y: 0, width: 2, height: size.height)),
                    with: .color(Color(.sRGB, red: 183 / 255, green: 181 / 255, blue: 73 / 255)))
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct ReminderButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.62 : 1)
    }
}
