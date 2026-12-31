import SwiftUI

/// One choice in a row of words: the current one is black over a black line.
struct MainTab: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            // The heavier weight keeps its room, so choosing a tab never moves the others.
            Text(title).fontWeight(.semibold).hidden()
                .overlay(alignment: .leading) {
                    Text(title).fontWeight(selected ? .semibold : .medium).fixedSize()
                        .foregroundStyle(selected ? MainTheme.text : MainTheme.muted)
                }
                .font(.system(size: 14)).lineLimit(1).fixedSize()
                .padding(.vertical, 5)
                .overlay(alignment: .bottom) {
                    if selected { Capsule().fill(MainTheme.text).frame(height: 2) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}
