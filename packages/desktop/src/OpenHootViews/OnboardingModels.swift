import OpenHootDesktop
import OpenHootInterface
import OpenHootModelLibrary
import OpenHootPresentation
import SwiftUI

/// Setup reports progress only. Model selection remains available on Home and in Settings.
struct OnboardingModelProgress: View {
    let status: HomeSetup.Model

    var body: some View {
        HStack(spacing: 6) {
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
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(L10n.text("离线语音输入", "Offline dictation")).font(.system(size: 22, weight: .semibold))
                    Spacer()
                    Button(L10n.text("完成", "Done")) { dismiss() }.buttonStyle(PageButtonStyle())
                }
                if models.dictationSettingsToRecover == nil {
                    Text(
                        L10n.text(
                            "OpenHoot 会从 Hugging Face 下载推荐的语音模型和可选的润色模型。你可以取消下载，改选其他模型。",
                            "OpenHoot downloads the recommended speech and optional polish models from Hugging Face. You can cancel the download to choose different models."
                        )
                    ).foregroundStyle(MainTheme.muted).fixedSize(horizontal: false, vertical: true)
                }
                TranscriptionModelSettings(models: models, onboarding: true)
            }.padding(20)
        }.frame(width: 620, height: 436).background(MainTheme.panel)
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
