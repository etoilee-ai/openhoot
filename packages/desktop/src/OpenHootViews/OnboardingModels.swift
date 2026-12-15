import OpenHootDesktop
import OpenHootInterface
import OpenHootModelLibrary
import OpenHootPresentation
import SwiftUI

/// Show only speech progress. Polish continues in the background and can be managed in the popover.
struct OnboardingModelBadge: View {
    let models: TranscriptionModels
    @State private var choosing = false

    var body: some View {
        Button {
            choosing.toggle()
        } label: {
            HStack(spacing: 7) {
                switch models.badgeStatus {
                case .verificationPending:
                    Label(L10n.text("语音模型待校验", "Speech verification pending"), systemImage: "clock")
                case .downloading(let percent):
                    SetupNode(mark: .busy(percent.map { Double($0) / 100 })).scaleEffect(0.7)
                    if let percent {
                        Text(L10n.text("语音模型 \(percent)%", "Speech model \(percent)%"))
                    } else {
                        Text(L10n.text("语音模型正在校验", "Verifying speech model"))
                    }
                case .failed:
                    Label(
                        L10n.text("语音模型安装失败", "Speech model installation failed"), systemImage: "exclamationmark.circle"
                    )
                case .settingsUnavailable:
                    Label(L10n.text("检查语音输入设置", "Check dictation settings"), systemImage: "exclamationmark.circle")
                case .unavailable:
                    Label(L10n.text("检查语音模型", "Check speech model"), systemImage: "exclamationmark.circle")
                case .ready:
                    Label(L10n.text("语音模型已就绪", "Speech model ready"), systemImage: "checkmark.circle")
                case .downloaded:
                    Label(L10n.text("使用语音模型", "Use speech model"), systemImage: "cpu")
                case .missing:
                    Label(L10n.text("下载语音模型", "Download speech model"), systemImage: "arrow.down.circle")
                }
            }
            .font(.system(size: 12.5, weight: .medium)).monospacedDigit()
            .padding(.horizontal, 12).frame(height: LanguageMenu.height)
            .background(MainTheme.accentSoft, in: Capsule())
            .overlay(Capsule().strokeBorder(MainTheme.accent.opacity(0.4)))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("onboarding.models")
        .popover(isPresented: $choosing, arrowEdge: .bottom) {
            OnboardingModelPicker(models: models)
        }
    }
}

struct OnboardingModelPicker: View {
    let models: TranscriptionModels
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(L10n.text("离线语音输入", "Offline dictation")).font(.headline)
                    Spacer()
                    Button(L10n.text("完成", "Done")) { dismiss() }.buttonStyle(MainButtonStyle())
                }
                if models.dictationSettingsToRecover == nil {
                    Text(
                        L10n.text(
                            "OpenHoot 会从 Hugging Face 下载推荐的语音模型和可选的润色模型。下载时可以继续练习，也可以取消下载，改选其他模型。",
                            "OpenHoot downloads the recommended speech and optional polish models from Hugging Face. Keep practicing or cancel to choose different models."
                        )
                    ).foregroundStyle(MainTheme.muted).fixedSize(horizontal: false, vertical: true)
                }
                TranscriptionModelSettings(models: models, onboarding: true)
            }.padding(20)
        }.frame(width: 620, height: 436)
    }
}

extension TranscriptionModels {
    private var speechCheckStatus: HomeSetup.Model? {
        guard speechVerificationPending else { return nil }
        return isVerifyingSpeech ? .downloading(nil) : .verificationPending
    }

    /// Home remains ready while a different speech model is being downloaded in Settings.
    var setupStatus: HomeSetup.Model {
        if let busyID, busyID == dictationRecognizer?.id { return badgeStatus }
        if let speechCheckStatus { return speechCheckStatus }
        return captureNotice(forDictation: true) == nil ? .ready : badgeStatus
    }

    var badgeStatus: HomeSetup.Model {
        if dictationSettingsToRecover != nil, captureNotice(forDictation: true) != nil { return .settingsUnavailable }
        if let busyID, let model = LocalSpeechModel.catalog.first(where: { $0.id == busyID }), !isDiscardingDownload {
            let percent = received.flatMap { bytes in
                bytes < model.bytes && model.bytes > 0 ? Int(Double(bytes) / Double(model.bytes) * 100) : nil
            }
            return .downloading(percent)
        }
        if let speechCheckStatus { return speechCheckStatus }
        if captureNotice(forDictation: true) == nil { return .ready }
        guard let model = setupModel else { return .unavailable }
        if failedID == model.id { return .failed }
        return needsDownload(model) ? .missing : .downloaded
    }
}
