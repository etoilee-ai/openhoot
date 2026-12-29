import OpenHootDesktop
import OpenHootPresentation

/// What dictation keeps on this Mac, as the main window's pages read and edit it.
@MainActor
package struct DictationStores {
    package let tally: OpenHootInputTally
    package let history: OpenHootInputHistory
    package let usage: DictationUsage
    package let dictionary: DictationDictionary
    /// Nil where no recording can exist, as in previews and tests.
    package let recordings: DictationRecordings?

    package init(
        tally: OpenHootInputTally = .init(), history: OpenHootInputHistory = .init(),
        usage: DictationUsage = .init(), dictionary: DictationDictionary = .init(),
        recordings: DictationRecordings? = nil
    ) {
        self.tally = tally
        self.history = history
        self.usage = usage
        self.dictionary = dictionary
        self.recordings = recordings
    }

    /// Deleting a dictation takes its recording along. The daily numbers keep counting it.
    func delete(_ id: String) {
        history.remove(id: id)
        recordings?.remove(id)
    }
}
