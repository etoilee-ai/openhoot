import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

extension SkydivePresentation {
    /// A generic pointer event cannot replace a more specific gesture in the same call.
    package func showPointerAction(_ kind: SkydivePointerEvent.Kind) {
        guard phase == .acting else { return }
        switch kind {
        case .move: actionLabel = L10n.text("正在定位", "Moving")
        case .click: actionLabel = L10n.text("正在点按", "Clicking")
        case .typing: actionLabel = L10n.text("正在输入", "Typing")
        case .scroll: actionLabel = L10n.text("正在滚动", "Scrolling")
        case .key:
            if operation != SkydiveKeyHold.name { actionLabel = L10n.text("正在按键", "Pressing a key") }
        case .working:
            if actionLabel == nil && operation == nil { actionLabel = L10n.text("正在处理", "Working") }
        case .mouse, .success, .failure, .hidden: break
        }
    }
}

/// A draft takes the task's place while the activity below it keeps updating.
struct SkydiveStatusLine {
    enum Source { case status, speech, transcript, thinking, progress, reply }
    let text: String
    var source: Source = .status
    var failed = false
    var speaking: Bool { source == .speech }
    var thinking: Bool { source == .thinking }
    var followsLatest: Bool { source != .status && source != .progress }

    @MainActor static func current(_ session: SkydivePresentation, belowTask: Bool = false) -> Self? {
        guard let line = belowTask ? session.activityLine : session.line else { return nil }
        if !belowTask, session.speaking != nil { return Self(text: line, source: .speech) }
        if session.phase == .listening {
            return Self(text: line, failed: session.resultFailed)
        }
        if !belowTask, session.operation == nil, session.actionLabel == nil,
            session.phase == .understanding || session.phase == .acting,
            let speech = session.currentSpeech
        {
            return Self(text: speech.text, source: .transcript)
        }
        if session.isThinking { return Self(text: line, source: .thinking) }
        if session.stage != nil { return Self(text: line, source: .progress) }
        return Self(text: line, source: session.streamedCaption == nil ? .status : .reply)
    }

    /// Keep the newest words visible as speech, summaries and replies grow.
    var caption: String {
        let excerpt = followsLatest ? text.suffix(160) : text.prefix(160)
        return excerpt.split(whereSeparator: \.isNewline).joined(separator: " ")
    }
}

/// Beside the microphone on external displays, below the camera on notched displays.
struct SkydiveStatusOverlay: View {
    let session: SkydivePresentation

    var body: some View {
        let task = session.islandTask
        VStack(spacing: 3) {
            if let task {
                let speaking = session.speaking != nil
                Text(verbatim: task.split(whereSeparator: \.isNewline).joined(separator: " "))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .truncationMode(speaking ? .head : .middle)
                    .accessibilityLabel(Text(verbatim: task))
                    .accessibilityValue(
                        speaking ? SkydivePresentation.Phase.listening.title : L10n.text("当前任务", "Current task")
                    )
                    .accessibilityIdentifier("skydive.overlay.task")
                    .transition(.identity)
            }
            if let line = SkydiveStatusLine.current(session, belowTask: task != nil) {
                activity(line, belowTask: task != nil)
            }
        }
        .transaction { $0.animation = nil }
    }

    private func activity(_ line: SkydiveStatusLine, belowTask: Bool) -> some View {
        HStack(spacing: 5) {
            if line.thinking || line.source == .progress {
                Image(systemName: line.thinking ? "brain" : "scope")
                    .font(.system(size: 11, weight: .medium))
                    .fixedSize()
            }
            Text(verbatim: line.caption)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .truncationMode(line.followsLatest ? .head : .tail)
        }
        .foregroundStyle(line.failed ? Color.orange : Palette.text.opacity(belowTask ? 0.76 : 0.9))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: line.caption))
        .accessibilityValue(
            line.thinking
                ? L10n.text("正在思考", "Thinking")
                : line.source == .progress
                    ? L10n.text("阶段目标", "Current objective")
                    : line.speaking ? SkydivePresentation.Phase.listening.title : session.phaseTitle
        )
        .accessibilityIdentifier("skydive.overlay.caption")
    }
}
