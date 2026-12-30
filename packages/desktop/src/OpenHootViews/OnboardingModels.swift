import OpenHootDesktop
import OpenHootInterface
import OpenHootModelLibrary
import OpenHootPresentation
import SwiftUI

struct OnboardingLanguagePicker: View {
    let models: TranscriptionModels

    private var selected: DictationLanguage { models.onboardingLanguage ?? models.dictation.language }

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            Text(L10n.text("选择听写语言", "Choose your dictation language"))
                .font(.system(size: 32, weight: .bold)).foregroundStyle(MainTheme.text)
                .lineLimit(1).minimumScaleFactor(0.72)
            VStack(spacing: 10) {
                option(.english, symbol: "Aa")
                option(.chinese, symbol: "文")
                if models.dictation.language == .model { option(.model, symbol: "…") }
            }
        }
    }

    private func option(_ language: DictationLanguage, symbol: String) -> some View {
        let chosen = language == selected
        let shape = RoundedRectangle(cornerRadius: 12)
        return Button {
            models.onboardingLanguage = language
        } label: {
            HStack(spacing: 14) {
                Text(symbol).font(.system(size: 18, weight: .medium, design: .serif))
                    .foregroundStyle(chosen ? MainTheme.accent : MainTheme.muted)
                    .frame(width: 32, height: 32)
                    .background(chosen ? MainTheme.panel : MainTheme.soft, in: RoundedRectangle(cornerRadius: 8))
                Text(language.title).font(.system(size: 15, weight: .medium)).foregroundStyle(MainTheme.text)
                Spacer()
                Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 19)).foregroundStyle(chosen ? MainTheme.accent : MainTheme.strongLine)
            }
            .padding(.horizontal, 16).frame(height: 60)
            .background(chosen ? MainTheme.accentSoft : MainTheme.panel, in: shape)
            .overlay(shape.strokeBorder(chosen ? MainTheme.accent : MainTheme.line, lineWidth: chosen ? 1.5 : 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(language.title)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("onboarding.language.\(language.rawValue)")
    }
}

/// The example follows the draft, without starting the microphone or requiring a model.
struct OnboardingLanguageSample: View {
    let language: DictationLanguage

    private static let bars: [CGFloat] = [
        6, 9, 14, 9, 20, 32, 49, 32, 16, 10, 22, 45, 75, 98, 66, 40, 52, 28, 12,
        8, 21, 34, 25, 53, 85, 114, 87, 58, 36, 18, 33, 49, 32, 20, 9, 14, 8, 6,
    ]

    var body: some View {
        VStack(spacing: 40) {
            HStack(spacing: 4) {
                ForEach(Self.bars.indices, id: \.self) { index in
                    Capsule().frame(maxWidth: 6).frame(height: Self.bars[index])
                }
            }
            .foregroundStyle(
                LinearGradient(
                    colors: [MainTheme.particleSpark, MainTheme.accent, MainTheme.brandDeep],
                    startPoint: .leading, endPoint: .trailing)
            )
            .shadow(color: MainTheme.accent.opacity(0.16), radius: 9, y: 6)
            HStack(spacing: 2) {
                Text(language == .chinese ? "我们下午三点见。" : "Let’s meet at three.")
                    .font(.system(size: 26, weight: .medium)).foregroundStyle(MainTheme.text)
                    .lineLimit(1).minimumScaleFactor(0.8)
                Capsule().fill(MainTheme.accent).frame(width: 2, height: 30)
            }
            .padding(.vertical, 24).padding(.horizontal, 32)
            .background(MainTheme.panel, in: RoundedRectangle(cornerRadius: 18))
            .shadow(color: MainTheme.particle.opacity(0.15), radius: 22, y: 12)
        }
        .frame(maxWidth: 380)
        .accessibilityHidden(true)
    }
}

/// Setup reports progress only. Model selection remains available on Home and in Settings.
struct OnboardingModelProgress: View {
    let status: HomeSetup.Model

    var body: some View {
        HStack(spacing: 8) {
            switch status {
            case .downloading(let percent):
                SetupNode(mark: .busy(percent.map { Double($0) / 100 })).scaleEffect(0.7)
                if let percent {
                    Text(L10n.text("语音模型 \(percent)%", "Speech model \(percent)%"))
                } else {
                    Text(L10n.text("正在校验语音模型", "Verifying speech model"))
                }
            case .verificationPending:
                Text(L10n.text("语音模型待校验", "Speech verification pending"))
            case .settingsUnavailable:
                Text(L10n.text("无法读取语音输入设置", "Can't read dictation settings")).foregroundStyle(MainTheme.danger)
            case .failed:
                Text(L10n.text("语音模型安装失败", "Speech model installation failed")).foregroundStyle(MainTheme.danger)
            case .ready:
                Text(L10n.text("语音模型已就绪", "Speech model ready"))
            case .missing, .unavailable, .downloaded:
                EmptyView()
            }
        }
        .font(.system(size: 12.5)).monospacedDigit()
        .foregroundStyle(MainTheme.muted)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityIdentifier("onboarding.models")
    }
}

struct OnboardingModelPicker: View {
    let models: TranscriptionModels
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(L10n.text("语音输入模型", "Dictation models")).font(.headline)
                    Spacer()
                    Button(L10n.text("完成", "Done")) { dismiss() }.buttonStyle(MainButtonStyle())
                }
                if models.dictationSettingsToRecover == nil {
                    Text(
                        L10n.text(
                            "语音识别在本机完成。自动润色会将转写发给已连接的 AI 订阅，超时保留原文。未连接时使用从 Hugging Face 下载的本机模型。",
                            "Speech recognition runs on this Mac. Automatic polish sends transcripts to your connected AI subscription and keeps the original text on timeout. Offline polish uses a local model from Hugging Face."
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
