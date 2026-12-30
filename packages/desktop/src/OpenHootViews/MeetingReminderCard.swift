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
            let layout = stacked ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 8))
            VStack(spacing: 9) {
                layout {
                    status.contentShape(Rectangle()).onTapGesture { action(.focus) }
                    controls(compact: compact && !stacked)
                        .frame(width: compact && !stacked ? 134 : min(172, width - 28), height: 42)
                }
                if let agent {
                    let name = AgentSetup.name(agent)
                    Text(
                        text(
                            "停止后，\(name) 可能将会议文字发往云端生成标题或摘要。",
                            "After you stop, \(name) may send meeting text to the cloud.")
                    )
                    .font(.system(size: 11)).foregroundStyle(Color(white: 0.78))
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("meeting-reminder-sharing")
                }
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

    private var status: some View {
        HStack(spacing: 10) {
            Group {
                if let icon {
                    Image(nsImage: icon).resizable().interpolation(.high)
                        .scaledToFill().scaleEffect(1.22).clipShape(Circle())
                } else {
                    Image(systemName: "video.fill").font(.system(size: 11)).foregroundStyle(.white)
                        .frame(width: 20, height: 20).background(Color.blue, in: Circle())
                }
            }
            .frame(width: 20, height: 20).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(text("检测到会议", "Meeting detected"))
                    .font(.system(size: 14, design: .rounded)).foregroundStyle(.white)
                    .lineLimit(1).minimumScaleFactor(0.8)
                HStack(spacing: 5) {
                    Circle().fill(Color(red: 0.07, green: 0.76, blue: 0.54))
                        .frame(width: 6, height: 6).accessibilityHidden(true)
                    Text(text("现在", "Now")).font(.system(size: 12, design: .rounded)).foregroundStyle(Color(white: 0.6))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private static let owl = DesktopRuntime.brandMarkURL.flatMap { NSImage(contentsOf: $0) }

    private func controls(compact: Bool) -> some View {
        let title = text("开始会议", "Start Meeting")
        let shape = RoundedRectangle(cornerRadius: 8)
        return HStack(spacing: 0) {
            Button {
                action(.start)
            } label: {
                HStack(spacing: 8) {
                    if !compact {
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
                    }
                    Text(title).font(.system(size: 12, weight: .semibold, design: .rounded))
                        .lineLimit(1).minimumScaleFactor(0.85)
                }
                .padding(.leading, compact ? 0 : 9)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: compact ? .center : .leading)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(title)
            .accessibilityHint(text("请先征得所有参会者同意。", "Get everyone’s consent before recording."))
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
        .background(Color(red: 1, green: 1, blue: 0.92))
        .overlay(alignment: .bottomLeading) {
            TimelineView(.animation(minimumInterval: 0.25, paused: offer.paused)) { _ in
                GeometryReader { geometry in
                    let fraction =
                        offer.remaining(at: ProcessInfo.processInfo.systemUptime) / MeetingReminder.Offer.duration
                    Rectangle().fill(Color(red: 0.66, green: 0.67, blue: 0.14))
                        .frame(width: 2, height: geometry.size.height * fraction)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .padding(.leading, 1.5)
                }
            }
            .allowsHitTesting(false).accessibilityHidden(true)
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(.black.opacity(0.12)).allowsHitTesting(false))
    }
}

private struct ReminderButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.62 : 1)
    }
}
