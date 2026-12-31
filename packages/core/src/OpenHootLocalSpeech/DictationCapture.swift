import Foundation
import NaturalLanguage
import OpenHootKit
import OpenHootModelLibrary
import OpenHootPorts
import OpenHootSupport

extension LocalSpeech {
    /// Limit local editing to short, single-paragraph Chinese prose with the dictation recipe.
    /// Numbers, terms, links and structured text go to the full text model.
    package func polishShortText(_ text: String) async throws -> LocalModelReply? {
        guard text.count <= 120,
            text.allSatisfy({
                $0.unicodeScalars.allSatisfy(\.properties.isIdeographic)
                    || $0.isPunctuation || $0 == " "
            }),
            NLLanguageRecognizer.dominantLanguage(for: text) == .simplifiedChinese
        else { return nil }
        let id = "utter-polish-0.6b-q8_0"
        guard let output = try await polisher.polishIfReady(text, modelID: id),
            !output.isEmpty, output != text, output.count <= text.count * 2, output.count * 2 >= text.count,
            !output.contains(where: \.isNewline), output.contains(where: \.isLetter)
        else { return nil }
        return LocalModelReply(text: output, model: id)
    }

    /// Prepare the same installed models the next dictation will select.
    package func prepareDictation() {
        let models = DictationModels(selection: try? selected(), library: library)
        transcriptionWarmup.update(models.transcription) { [provider, fallback = models.fallback] target in
            try await provider.prepare(target, fallback: fallback)
        }
        polishWarmup.update(models.polishPreference(in: library), load: polisher.prepare)
    }

    /// Meeting shares model selection and fallback but always transcribes both sources live.
    package func meeting() throws -> any TranscriptionStream {
        try trackStream { _ in .meeting }.stream
    }

    private func trackStream(_ capture: (DictationSettings) -> TrackCapture) throws
        -> (stream: LocalSpeechStream, models: DictationModels)
    {
        let selection = try selected()
        let models = DictationModels(selection: selection, library: library)
        let settings = models.settings
        guard let transcription = models.transcription else {
            // An unreadable reset can hide an installed recognizer. Installing
            // another model cannot resolve the interrupted preference change.
            var detail = selection.resetError
            if case .failure(let error) = models.preferences { detail = error.localizedDescription }
            if let detail { throw CoreFailure(Self.problem(DictationSettingsError(detail: detail))) }
            throw CoreFailure(Self.problem(ModelSelectionError(language: settings.language.code)))
        }
        // Proofreading must not change recognizer selection. The transcriber
        // checks the verified model before enabling confidence collection.
        let stream = LocalSpeechStream(
            model: transcription.model, useMetal: transcription.useGPU, provider: provider,
            tracks: capture(settings),
            fallback: models.fallback)
        return (stream, models)
    }

    package func dictation(sensitive: Bool, systemAudio: Bool = false) throws -> DictationCapture {
        let (stream, models) = try trackStream { .dictation(speed: $0.liveTextSpeed, systemAudio: systemAudio) }
        let settings = models.settings
        if sensitive || settings.polish == .off { return (stream, nil) }
        let operation = Result { () throws -> PolishDictation? in
            _ = try models.preferences.get()
            switch settings.polish {
            case .off: return nil
            case .codex, .claude: return nil
            case .local, .recommended:
                return localPolisher(models)
            }
        }
        if case .success(nil) = operation { return (stream, nil) }
        let budget: Duration = .seconds(30)
        return (
            stream,
            { text in
                guard let polish = try operation.get() else { return nil }
                let call = Task { try await polish(text) }
                let timer = Task {
                    try await Task.sleep(for: budget)
                    call.cancel()
                }
                defer { timer.cancel() }
                return try await withTaskCancellationHandler {
                    try await call.value
                } onCancel: {
                    call.cancel()
                }
            }
        )
    }

    private func localPolisher(_ models: DictationModels) -> PolishDictation? {
        if models.settings.polish == .recommended && models.availablePolish.isEmpty { return nil }
        let selected = models.polishModel()
        var prepared: (@Sendable (String) async throws -> String)?
        if let selected {
            Task { [polisher] in
                prepared = try? await polisher.prepareCapture(
                    .init(selected, useGPU: models.polishGPU), prompt: models.settings.prompts[selected.id])
            }
        }
        return { [polisher] text in
            if let prepared { return try await prepared(text) }
            let model =
                selected ?? models.polishModel(detected: NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue)
            guard let model else { return nil }
            return try await polisher.run(
                model: model, useGPU: models.polishGPU, text: text, prompt: models.settings.prompts[model.id])
        }
    }
}

private struct DictationModels {
    let preferences: Result<DictationSettings, Error>
    let settings: DictationSettings
    let transcription: LocalModelConfiguration?
    let fallback: LocalTranscriptionProvider.Fallback?
    let availablePolish: [LocalSpeechModel]
    let polishGPU: Bool

    init(selection: SpeechModelLibrary.Selection?, library: SpeechModelLibrary) {
        preferences = Result { try library.dictationSettings() }
        settings = (try? preferences.get()) ?? DictationSettings()
        let language = settings.language
        let model = selection?.dictationRecognizer(for: language) { library.location(for: $0) != nil }
        fallback = { rejected in
            selection?.dictationRecognizer(
                for: language, installed: { library.location(for: $0) != nil }, rejecting: rejected)
        }
        let useGPU = (selection ?? .init()).gpuAccelerationEnabled
        transcription = model.map { LocalModelConfiguration($0, useGPU: useGPU) }
        availablePolish =
            settings.polish == .recommended
            ? LocalSpeechModel.polishCatalog.filter { library.location(for: $0) != nil } : []
        polishGPU = useGPU
    }

    var polishLanguage: String? {
        let hint = transcription?.model.language
        return settings.language.code ?? (hint == "auto" ? nil : hint)
    }

    func polishPreference(in library: SpeechModelLibrary) -> LocalPolishProvider.Preference {
        if let model = polishModel(), library.location(for: model) != nil {
            return .selected(.init(model, useGPU: polishGPU))
        }
        if (try? preferences.get().polish) == .recommended, polishLanguage == nil, !availablePolish.isEmpty {
            return .onDemand
        }
        return .disabled
    }

    func polishModel(detected: String? = nil) -> LocalSpeechModel? {
        switch try? preferences.get().polish {
        case .local(let id): return LocalSpeechModel.polishCatalog.first { $0.id == id }
        case .recommended:
            guard let language = polishLanguage ?? detected else { return nil }
            return DictationSettings.rankedPolish(for: language).first(where: availablePolish.contains)
        default: return nil
        }
    }
}

/// Coalesce repeated notifications during verification and cancel a superseded load.
@MainActor
final class ModelWarmup<Target: Equatable & Sendable> {
    private(set) var target: Target
    private var task: Task<Void, Never>?

    init(_ initialTarget: Target) { target = initialTarget }

    func update(_ next: Target, load: @escaping @Sendable (Target) async throws -> Void) {
        if task != nil, target == next { return }
        task?.cancel()
        target = next
        task = Task {
            try? await load(next)
            if !Task.isCancelled { task = nil }
        }
    }

    func cancel() { task?.cancel() }
}

private struct DictationSettingsError: LocalizedError {
    let detail: String
    var errorDescription: String? { "Could not read dictation settings. \(detail)" }
}

struct ModelSelectionError: LocalizedError {
    let language: String?
    var errorDescription: String? {
        language.map { "Install a dictation model for \($0) in Settings." } ?? "Install a dictation model in Settings."
    }
}
