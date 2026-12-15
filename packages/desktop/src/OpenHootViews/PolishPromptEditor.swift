import OpenHootDesktop
import OpenHootInterface
import OpenHootModelLibrary
import SwiftUI

struct PolishPromptEditor: View {
    let models: TranscriptionModels
    let model: LocalSpeechModel
    @Environment(\.dismiss) private var dismiss
    @State private var prompt: PolishPrompt
    @State private var error: String?

    init(models: TranscriptionModels, model: LocalSpeechModel) {
        self.models = models
        self.model = model
        _prompt = State(
            initialValue: models.dictation.prompts[model.id]
                ?? PolishPrompt(system: model.polish?.system ?? "", prefix: model.polish?.prefix ?? ""))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.variantName).font(.headline)
            Text(L10n.text("润色提示词", "Polish instructions"))
            TextEditor(text: $prompt.system).frame(height: 120)
            Text(L10n.text("语音输入前缀", "Transcript prefix"))
            TextEditor(text: $prompt.prefix).frame(height: 50)
            if let error { Text(error).font(.caption).foregroundStyle(MainTheme.danger) }
            HStack {
                Button(L10n.text("恢复推荐", "Reset to recommended")) {
                    models.setDictation { $0.prompts[model.id] = nil }
                    finish()
                }
                Spacer()
                Button(L10n.text("取消", "Cancel")) { dismiss() }
                Button(L10n.text("保存", "Save")) {
                    models.setDictation { $0.prompts[model.id] = prompt }
                    finish()
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 440)
    }

    private func finish() {
        if let failure = models.error { error = failure } else { dismiss() }
    }
}
