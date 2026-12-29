import OpenHootPresentation
import SwiftUI

/// Counts the History texts that contain each dictionary word, away from the main thread: on arrival
/// and whenever the words or History change while the window is open.
struct DictionaryUses: ViewModifier {
    let records: DictationStores
    var visible = true
    let counted: ([String: Int]) -> Void

    private struct Source: Equatable {
        let words: [DictationDictionary.Word]
        let items: [OpenHootInputHistory.Item]
        let visible: Bool
    }

    func body(content: Content) -> some View {
        let source = Source(
            words: records.dictionary.words, items: visible ? records.history.items : [], visible: visible)
        content.task(id: source) {
            guard source.visible else { return }
            let count = Task.detached(priority: .userInitiated) {
                // The dictionary never touched what Voice Assistant wrote.
                DictationDictionary.uses(
                    of: source.words, in: source.items.filter { $0.assistant != true }.map(\.text))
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
