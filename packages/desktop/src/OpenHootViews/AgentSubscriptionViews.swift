import AppKit
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// A subscription's icon: its desktop app's when one is on this Mac (Claude.app; ChatGPT.app or
/// Codex.app), else its name's first letter.
struct SubscriptionTile: View {
    let id: ExecutorsSnapshot.ID
    var size: CGFloat = 36

    private static let icons: [ExecutorsSnapshot.ID: NSImage] = InstalledAgents.apps
        .compactMapValues { bundles in
            bundles.lazy.compactMap {
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
            }
            .first.map { NSWorkspace.shared.icon(forFile: $0.path) }
        }

    var body: some View {
        ZStack {
            if let icon = Self.icons[id] {
                Image(nsImage: icon).resizable().interpolation(.high).scaledToFit()
                    .frame(width: size * 1.22, height: size * 1.22)
            } else {
                Text(id == .claude ? "C" : "G").font(.system(size: size * 0.42, weight: .bold))
                    .foregroundStyle(MainTheme.text)
                    .frame(width: size, height: size)
                    .background(MainTheme.active, in: RoundedRectangle(cornerRadius: size * 0.27))
                    .overlay(
                        RoundedRectangle(cornerRadius: size * 0.27).strokeBorder(
                            MainTheme.strongLine))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Choose the subscription for spoken tasks. OpenHoot locates its command-line tool automatically.
struct SubscriptionList: View {
    let rows: [AgentSubscription]
    let selected: ExecutorsSnapshot.ID?
    let pick: (ExecutorsSnapshot.ID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 0) {
                ForEach(rows) { row in
                    if row.id != rows.first?.id {
                        Divider().padding(.leading, 72).padding(.trailing, MainTheme.cardInset)
                    }
                    rowView(row)
                }
            }
            .mainCard()
            // Room for one line whether or not there is a note, so nothing below moves.
            Text(note ?? " ").font(.system(size: 12.5)).foregroundStyle(MainTheme.muted)
                .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
                .accessibilityHidden(note == nil)
        }
    }

    private var note: String? {
        rows.first { $0.id == selected }?.next
    }

    private func rowView(_ row: AgentSubscription) -> some View {
        let on = row.id == selected
        return Button {
            pick(row.id)
        } label: {
            HStack(spacing: 16) {
                SubscriptionRowLabel(row: row)
                radio(on)
            }
            .padding(.horizontal, MainTheme.cardInset).padding(.vertical, MainTheme.controlGap)
            .frame(minHeight: 76)
            .background(on ? MainTheme.side : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? [.isSelected] : [])
        .accessibilityLabel("\(row.title), \(row.note)")
    }

    private func radio(_ on: Bool) -> some View {
        ZStack {
            if on {
                Circle().fill(MainTheme.text)
                Image(systemName: "checkmark").font(.system(size: 9, weight: .bold))
                    .foregroundStyle(MainTheme.side)
            } else {
                Circle().strokeBorder(MainTheme.strongLine, lineWidth: 1.5)
            }
        }
        .frame(width: 20, height: 20)
    }
}

/// A subscription's icon, name and note.
struct SubscriptionRowLabel: View {
    let row: AgentSubscription

    var body: some View {
        HStack(spacing: 16) {
            SubscriptionTile(id: row.id)
            VStack(alignment: .leading, spacing: 4) {
                Text(row.title).font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(MainTheme.text)
                Text(row.note)
                    .font(.system(size: 12.5)).foregroundStyle(MainTheme.muted)
                    .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A dimmed backdrop with one dialog in the middle; a click outside does nothing.
struct ModalScrim<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ZStack {
            Color.black.opacity(0.18).contentShape(Rectangle()).onTapGesture {}
            content()
        }
        .transition(.opacity)
    }
}

/// Checks the selected local agent and follows its sign-in progress.
struct AgentConnectDialog: View {
    let id: ExecutorsSnapshot.ID
    let model: ActivityOverlayModel
    let send: (AppMessage) -> Void
    let close: () -> Void
    let later: () -> Void
    /// The check passed after the burst.
    let connected: (ReadySubscription) -> Void
    @State private var connect: AgentConnect

    init(
        id: ExecutorsSnapshot.ID, model: ActivityOverlayModel,
        send: @escaping (AppMessage) -> Void, close: @escaping () -> Void,
        later: @escaping () -> Void, connected: @escaping (ReadySubscription) -> Void
    ) {
        self.id = id
        self.model = model
        self.send = send
        self.close = close
        self.later = later
        self.connected = connected
        _connect = State(initialValue: AgentConnect(id))
    }

    var body: some View {
        ModalScrim {
            if let ready = model.readySubscription(id) {
                // A reconnect with an identical snapshot still needs a new success animation.
                ConnectBurst().task(id: ready) {
                    do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
                    guard !Task.isCancelled, model.readySubscription(id) == ready else { return }
                    connected(ready)
                }
            } else {
                dialog
            }
        }
        .onChange(of: model.currentExecutors?.executors.first { $0.id == id }, initial: true) { _, executor in
            if let message = connect.update(executor) { send(message) }
        }
    }

    private var account: String { connect.account }

    private var dialog: some View {
        VStack(alignment: .leading, spacing: 0) {
            SubscriptionTile(id: id, size: 28).padding(.bottom, 12)
            Text(L10n.text("连接 \(account)", "Connect \(account)"))
                .font(.system(size: 17, weight: .semibold)).foregroundStyle(MainTheme.text)
            Text(
                L10n.text(
                    "在 OpenHoot 中使用你的 \(account) 订阅。请登录 \(account) 以连接。",
                    "Use your \(account) subscription in OpenHoot. Sign in to \(account) to connect.")
            )
            .font(.system(size: 13)).foregroundStyle(MainTheme.muted).lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            Text(OnboardingText.polishNote)
                .font(.system(size: 13)).foregroundStyle(MainTheme.muted)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            if id == .codex, AppPreferences.proofreadingEnabled() {
                Text(OnboardingText.proofreadingNote)
                    .font(.system(size: 13)).foregroundStyle(MainTheme.muted)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            }
            section
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(L10n.text("稍后设置", "Set up later")) {
                    stopSignIn()
                    later()
                }
                .buttonStyle(MainButtonStyle())
                .accessibilityIdentifier("subscription.later")
                primary
            }
            .padding(.top, 22)
        }
        .padding(EdgeInsets(top: 22, leading: 24, bottom: 18, trailing: 24))
        .frame(width: 384, alignment: .leading)
        .background(MainTheme.panel, in: shape)
        .overlay(shape.strokeBorder(MainTheme.line))
        .overlay(alignment: .topTrailing) {
            Button {
                stopSignIn()
                close()
            } label: {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(MainTheme.muted).frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).padding(10).keyboardShortcut(.cancelAction)
            .accessibilityLabel(L10n.text("关闭", "Close"))
        }
        .shadow(color: .black.opacity(0.14), radius: 30, y: 24)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 16) }

    @ViewBuilder private var section: some View {
        switch connect.stage {
        case .checking:
            block {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    bold(L10n.text("正在检查 \(account)", "Checking \(account)"))
                }
            }
        case .connected:
            EmptyView()
        case .waiting:
            block(line: true) {
                bold(L10n.text("正在等待登录完成", "Waiting for the sign-in"))
                Text(L10n.text("请在浏览器里完成登录", "Finish signing in in the browser"))
                Text(
                    L10n.text(
                        "在 \(account) 里同意授权后，OpenHoot 会自动接上。",
                        "Once you allow access in \(account), OpenHoot connects on its own."))
                if connect.asksForCode { ExecutorCodeField(id: id, send: send).padding(.top, 8) }
            }
        case .signInFailed(let problem):
            block(line: true) {
                bold(L10n.text("没能完成登录", "Couldn't finish signing in"))
                failure(
                    problem ?? L10n.text("登录没有完成，请重试。", "The sign-in didn't finish. Try again."))
            }
        case .unavailable(let problem):
            block {
                bold(L10n.text("\(account) 现在还不能用", "\(account) is unavailable"))
                if let problem { failure(problem) }
            }
        }
    }

    private func block<Content: View>(line: Bool = false, @ViewBuilder _ content: () -> Content)
        -> some View
    {
        VStack(alignment: .leading, spacing: 3) { content() }
            .font(.system(size: 12.5)).foregroundStyle(MainTheme.muted).lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, line ? 14 : 0)
            .overlay(alignment: .top) {
                if line { Rectangle().fill(MainTheme.line).frame(height: 1) }
            }
            .padding(.top, 16)
    }

    private func bold(_ text: String) -> some View {
        Text(text).font(.system(size: 13, weight: .semibold)).foregroundStyle(MainTheme.text)
    }

    private func failure(_ text: String) -> some View {
        Text(text).foregroundStyle(MainTheme.danger)
    }

    @ViewBuilder private var primary: some View {
        let login = L10n.text("使用 \(account) 登录", "Sign in with \(account)")
        switch connect.stage {
        case .signInFailed, .unavailable:
            Button(L10n.text("重试", "Retry")) {
                if let message = connect.retry() { send(message) }
            }
            .buttonStyle(MainButtonStyle(primary: true)).keyboardShortcut(.defaultAction)
        case .waiting(let url, _):
            Button {
                if let url = connect.openPage() { NSWorkspace.shared.open(url) }
            } label: {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini).tint(.white)
                    Text(L10n.text("打开登录页", "Open sign-in page"))
                }
            }
            .buttonStyle(MainButtonStyle(primary: true)).disabled(url == nil)
        case .checking, .connected:
            Label(login, systemImage: "arrow.up.right").labelStyle(TrailingIcon())
                .modifier(DisabledButtonLook())
        }
    }

    private func stopSignIn() {
        if case .waiting = connect.stage { send(.executorCancel(id)) }
    }
}

/// The title, then its icon.
private struct TrailingIcon: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.title
            configuration.icon.font(.system(size: 10, weight: .semibold))
        }
    }
}

/// A primary button that cannot be pressed yet, drawn without a button so it takes no clicks.
private struct DisabledButtonLook: ViewModifier {
    func body(content: Content) -> some View {
        content.font(.system(size: 12.5, weight: .semibold)).foregroundStyle(MainTheme.side)
            .padding(.horizontal, 12).frame(height: 30)
            .background(MainTheme.primaryButton, in: RoundedRectangle(cornerRadius: 8)).opacity(0.45)
            .accessibilityAddTraits(.isButton).accessibilityRemoveTraits(.isStaticText)
    }
}

/// The connection worked: a check in a ring of short rays.
struct ConnectBurst: View {
    @State private var shown = false
    @ReduceMotion private var reduceMotion

    var body: some View {
        ZStack {
            ForEach(0..<10, id: \.self) { index in
                Capsule().fill(MainTheme.brandBright).frame(width: 3, height: 9)
                    .offset(y: -(shown ? 56 + CGFloat(index % 3) * 4 : 34))
                    .rotationEffect(.radians(Double(index) * .pi / 5 + 0.25))
                    .opacity(shown ? 1 : 0)
            }
            Circle().fill(MainTheme.text).frame(width: 64, height: 64)
            Image(systemName: "checkmark").font(.system(size: 26, weight: .bold))
                .foregroundStyle(MainTheme.side)
        }
        .frame(width: 160, height: 160)
        .scaleEffect(shown ? 1 : 0.7)
        .onAppear {
            withAnimation(reduceMotion ? nil : .spring(response: 0.45, dampingFraction: 0.6)) {
                shown = true
            }
        }
        .accessibilityElement()
        .accessibilityLabel(L10n.text("已连接", "Connected"))
    }
}

/// Home's subscription picker.
struct SubscriptionSheet: View {
    let rows: [AgentSubscription]
    let cancel: () -> Void
    let connect: (ExecutorsSnapshot.ID) -> Void
    @State private var picked: ExecutorsSnapshot.ID?

    private var selected: ExecutorsSnapshot.ID? { picked ?? AgentSubscription.preselected(rows) }

    var body: some View {
        ModalScrim {
            VStack(alignment: .leading, spacing: 0) {
                Text(L10n.text("连接你的 AI 订阅", "Connect your AI subscription"))
                    .font(.system(size: 17, weight: .semibold)).foregroundStyle(MainTheme.text)
                Text(OnboardingText.subscriptionNote).font(.system(size: 13))
                    .foregroundStyle(MainTheme.muted).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 6)
                SubscriptionList(rows: rows, selected: selected, pick: { picked = $0 })
                    .padding(.top, 16)
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    Button(L10n.text("取消", "Cancel"), action: cancel)
                        .buttonStyle(MainButtonStyle()).keyboardShortcut(.cancelAction)
                    Button(L10n.text("连接", "Connect")) {
                        if let selected { connect(selected) }
                    }
                    .buttonStyle(MainButtonStyle(primary: true)).keyboardShortcut(.defaultAction)
                    .disabled(selected == nil)
                }
                .padding(.top, 14)
            }
            .padding(EdgeInsets(top: 22, leading: 24, bottom: 18, trailing: 24))
            .frame(width: 460, alignment: .leading)
            .background(
                MainTheme.panel,
                in: RoundedRectangle(cornerRadius: 16)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16).strokeBorder(
                    MainTheme.line)
            )
            .shadow(color: .black.opacity(0.14), radius: 30, y: 24)
            .accessibilityAddTraits(.isModal)
        }
    }
}

/// Agent capabilities disclosed on Home and in Settings.
enum OnboardingText {
    static var polishNote: String {
        L10n.text(
            "自动润色会将转写发给已连接的 AI 订阅，关闭校对也会发送。可在语音输入设置中改用本机润色。",
            "Automatic polish sends transcripts to a connected AI subscription even with proofreading off. Choose a local model in dictation settings for offline polish."
        )
    }

    static var proofreadingNote: String {
        if AppPreferences.parallelProofreadingRequested() {
            return L10n.text(
                "已启用并行校对。Codex 可在录音时向 OpenAI 发送未脱敏正文、词条、转写和录音。取消后已发送的片段无法撤回，可能消耗订阅额度。",
                "Parallel proofreading can send unredacted context, terms, transcripts and audio to OpenAI through Codex while you speak. Cancelling cannot recall sent clips. This can use credits."
            )
        }
        if AppPreferences.supportsVisibleContext() {
            return L10n.text(
                "校对默认开启。连接 Codex 后，录音时可能向 OpenAI 发送输入框上方的未脱敏正文，随后发送转写和词条，按需发送录音。可能消耗订阅额度。",
                "Proofreading is on by default. Codex may send unredacted text above the field to OpenAI while you speak, then transcripts, terms and audio as needed. This can use credits."
            )
        }
        return L10n.text(
            "校对默认开启，含无法回读的输入框。连接后，Codex 会将每段可校对的转写和词条发给 OpenAI，按需发送录音，可能消耗订阅额度。",
            "Proofreading is on by default, even in fields without readback. Codex sends each eligible transcript and dictionary terms to OpenAI, plus audio when needed. This can use credits."
        )
    }

    static var subscriptionNote: String {
        L10n.text(
            "语音助手使用 Claude Code 或 Codex 订阅额度，可联网、读写文件和运行命令，无需逐次确认。",
            "Voice Assistant uses Claude Code or Codex credits. It can go online, read and edit files and run commands without asking each time."
        ) + "\n" + polishNote + "\n" + proofreadingNote
    }
}

extension InstalledAgents {
    /// The traces as the subscription rows take them.
    var found: [ExecutorsSnapshot.ID: (folder: String?, app: String?, lastUsed: Date?)] {
        traces.mapValues { (folder: $0.folder, app: $0.app, lastUsed: $0.lastUsed) }
    }
}

/// The code Claude Code's fallback sign-in page shows, passed to the waiting login. It is shown
/// only while a sign-in takes one, so each sign-in starts with an empty field.
struct ExecutorCodeField: View {
    let id: ExecutorsSnapshot.ID
    let send: (AppMessage) -> Void
    @State private var code = ""
    @State private var codeSent = false

    var body: some View {
        if codeSent {
            Text(L10n.text("已提交授权码，正在完成登录…", "Code sent, finishing the sign-in…"))
                .font(.system(size: 12.5)).foregroundStyle(MainTheme.muted)
        } else {
            HStack(spacing: 8) {
                TextField(L10n.text("授权码", "Authorization code"), text: $code)
                    .textFieldStyle(.roundedBorder).font(.system(size: 12.5)).frame(maxWidth: 320)
                    .onSubmit(submit)
                Button(L10n.text("提交", "Submit"), action: submit)
                    .buttonStyle(MainButtonStyle())
                    .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func submit() {
        let value = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        send(.executorLoginCode(id, code: value))
        codeSent = true
    }
}
