import OpenHootContracts
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

struct MeetingTranscript: View {
    let session: MeetingSessionModel
    let colors: MeetingNoteColors
    let query: String
    let short: Bool
    @State private var following = true
    @State private var reading = false

    var body: some View {
        let turns = session.note.turns
        let rows =
            query.isEmpty
            ? Array(turns.indices)
            : turns.indices.filter {
                turns[$0].text.localizedCaseInsensitiveContains(query)
            }
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: short ? 12 : 18) {
                    ForEach(rows, id: \.self) { index in
                        MeetingBubble(turn: turns[index], colors: colors)
                    }
                    if rows.isEmpty && (!query.isEmpty || !session.isLive && session.problem == nil) {
                        Text(query.isEmpty ? L10n.text("没有转写内容", "No transcript") : L10n.text("没有匹配的内容", "No matches"))
                            .foregroundStyle(colors.muted)
                    }
                    Color.clear.frame(height: 1).id("latest")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, short ? 10 : 20)
            }
            .defaultScrollAnchor(.top, for: .alignment)
            .defaultScrollAnchor(session.isLive ? .bottom : .top, for: .initialOffset)
            .onScrollPhaseChange { _, phase in
                reading = phase == .tracking || phase == .interacting || phase == .decelerating
            }
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentSize.height - geometry.visibleRect.maxY
            } action: { _, remaining in
                if remaining <= 6 || reading { following = remaining <= 6 }
            }
            .onScrollGeometryChange(for: CGFloat.self) {
                $0.contentSize.height - $0.containerSize.height
            } action: { _, _ in
                // Wait until the new bubble has a frame. A reader scrolling up always takes priority.
                Task { @MainActor in
                    guard session.isLive, following, !reading, query.isEmpty else { return }
                    proxy.scrollTo("latest", anchor: .bottom)
                }
            }
            .overlay(alignment: .bottom) {
                if session.isLive && !following && query.isEmpty {
                    Button {
                        following = true
                        proxy.scrollTo("latest", anchor: .bottom)
                    } label: {
                        Label(L10n.text("回到最新", "Jump to latest"), systemImage: "arrow.down")
                            .font(.system(size: 12, weight: .medium)).padding(.horizontal, 12).frame(height: 30)
                            .background(colors.line, in: Capsule())
                    }
                    .padding(.bottom, 4)
                }
            }
        }
    }
}

private struct MeetingBubble: View {
    let turn: MeetingTurn
    let colors: MeetingNoteColors

    var body: some View {
        let microphone = turn.source == .microphone
        let tint = microphone ? colors.color(0x9856bb, 0xd8a3ff) : colors.color(0x307b96, 0x7acee7)
        let fill = microphone ? colors.color(0xf7ecff, 0x382842) : colors.color(0xe9f5fa, 0x21373f)
        VStack(alignment: .leading, spacing: 6) {
            Text(turn.source.label).foregroundStyle(tint).padding(.leading, 6)
            Text(turn.text).lineSpacing(4).textSelection(.enabled)
                .foregroundStyle(turn.isFinal ? colors.ink : colors.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(fill, in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHint(turn.isFinal ? "" : L10n.text("转写草稿", "Draft transcript"))
        }
        .font(.system(size: 14, weight: .medium))
    }
}
