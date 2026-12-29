import OpenHootPresentation
import SwiftUI

/// Counts the History texts that contain each dictionary word, away from the main thread: on arrival
/// and whenever the words or History change.
struct DictionaryUses: ViewModifier {
    let records: DictationStores
    let counted: ([String: Int]) -> Void

    private struct Source: Equatable {
        let words: [DictationDictionary.Word]
        let items: [OpenHootInputHistory.Item]
    }

    func body(content: Content) -> some View {
        let source = Source(words: records.dictionary.words, items: records.history.items)
        content.task(id: source) {
            let count = Task.detached(priority: .userInitiated) {
                DictationDictionary.uses(of: source.words, in: source.items.map(\.text))
            }
            let uses = await withTaskCancellationHandler {
                await count.value
            } onCancel: {
                count.cancel()
            }
            if !Task.isCancelled { counted(uses) }
        }
    }
}
