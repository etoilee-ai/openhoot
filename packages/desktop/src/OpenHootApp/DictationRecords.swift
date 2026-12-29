import AppKit
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation

/// Loads and saves what dictation keeps on this Mac: History, the daily numbers, the dictionary and,
/// when switched on, recordings.
extension AppController {

    /// An unreadable file is set aside rather than overwritten; one that can't be set aside is
    /// never written over. A failed save is said once on the island, and the change stays in
    /// memory until OpenHoot quits.
    private func records<Value>(
        _ name: OpenHootInputHistoryFile.Name, problem: AppText, decode: (Data) throws -> Value
    ) -> (saved: Value?, save: (Data) -> Void) {
        let file = OpenHootInputHistoryFile(home: openHootHome, name: name)
        var saved: Value?
        var writable = true
        do {
            if let data = try file.read() { saved = try decode(data) }
        } catch {
            do { try file.setAside() } catch { writable = false }
        }
        var told = false
        return (
            saved,
            { [weak self] data in
                if writable, (try? file.write(data)) != nil { return }
                guard !told else { return }
                told = true
                self?.model.inform(problem)
            }
        )
    }

    func loadOpenHootInputHistory() -> OpenHootInputHistory {
        let (items, save) = records(
            .history, problem: AppText("语音记录没能保存到这台 Mac", "Couldn't save History on this Mac"),
            decode: OpenHootInputHistory.decode)
        let history = OpenHootInputHistory(items: items ?? [], save: save)
        openHootInputExpiry = Task { [weak history, recordings] in
            while !Task.isCancelled {
                await Task.detached { recordings.expire() }.value
                try? await Task.sleep(for: .seconds(60 * 60))
                history?.expire()
            }
        }
        return history
    }

    /// The first launch with daily numbers counts what History still has.
    func loadDictationUsage() -> DictationUsage {
        let (saved, save) = records(
            .usage, problem: AppText("使用统计没能保存到这台 Mac", "Couldn't save usage numbers on this Mac"),
            decode: DictationUsage.decode)
        return DictationUsage(saved: saved, history: openHootInputHistory.items, save: save)
    }

    func loadDictationDictionary() -> DictationDictionary {
        let (words, save) = records(
            .dictionary, problem: AppText("词典没能保存到这台 Mac", "Couldn't save the dictionary on this Mac"),
            decode: DictationDictionary.decode)
        return DictationDictionary(words: words ?? [], save: save)
    }

    // MARK: Recordings

    /// Called once the field is known not to be private. System audio carries other people's
    /// voices, so those dictations keep their text only.
    func beginDictationRecording(systemAudio: Bool) {
        dictationRecording =
            AppPreferences.keepsRecordings() && !systemAudio ? (dictation.id, DictationRecording()) : nil
    }

    /// Switched off before the text arrived, it is off for that dictation too, also when it is
    /// switched on again meanwhile.
    func dropRecordingIfSwitchedOff() {
        if dictationRecording != nil, !AppPreferences.keepsRecordings() { dictationRecording = nil }
    }

    /// The sound reaches the disk only here, after the text was delivered outside a private field.
    func saveDictationRecording(id: String) {
        guard let recording = dictationRecording, recording.id == id else { return }
        dictationRecording = nil
        Task { [recordings, weak self] in
            let saved = await Task.detached { (try? recordings.save(recording.audio, id: id)) != nil }.value
            guard let self else { return }
            guard saved else { return model.inform(AppText("这段录音没能保存", "Couldn't save this recording")) }
            // Deleted while its sound was being written.
            guard openHootInputHistory.items.contains(where: { $0.id == id }) else { return recordings.remove(id) }
            openHootInputHistory.recordingSaved(id)
        }
    }

    /// The app that text is about to go to.
    static func frontApp(_ app: NSRunningApplication? = NSWorkspace.shared.frontmostApplication) -> DictationApp? {
        guard let app, let id = app.bundleIdentifier else { return nil }
        return DictationApp(bundleID: id, name: app.localizedName ?? id)
    }
}
