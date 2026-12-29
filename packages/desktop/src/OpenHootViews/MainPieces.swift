import OpenHootContracts
import OpenHootInterface
import SwiftUI

package struct MainNotice: View {
    package let text: String
    package let symbol: String
    package var body: some View {
        Label(text, systemImage: symbol).font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }
}

package struct MainEmptyState<Action: View>: View {
    package let title: String
    package let symbol: String
    package let text: String
    @ViewBuilder let action: () -> Action
    package var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 22)).foregroundStyle(.secondary)
                .frame(width: 52, height: 52).background(MainTheme.soft, in: Circle())
            Text(title).font(.system(size: 16, weight: .bold)).padding(.top, 6)
            Text(text).font(.system(size: 13.5)).foregroundStyle(MainTheme.muted).lineSpacing(6)
                .frame(
                    maxWidth: 420)
            action().padding(.top, 4)
        }.multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.top, 48).padding(
            .bottom, 32)
    }
}

/// The interface language, reachable before Settings is: through onboarding.
struct LanguageMenu: View {
    static let height: CGFloat = 30
    @AppStorage(AppPreferences.languageKey) private var language = AppPreferences.systemLanguage()

    var body: some View {
        Menu {
            ForEach(AppLanguage.allCases) { option in
                Button {
                    language = option
                } label: {
                    if option == language {
                        Label(option.name, systemImage: "checkmark")
                    } else {
                        Text(option.name)
                    }
                }
            }
        } label: {
            Label(language.name, systemImage: "globe").font(.system(size: 12.5))
                .foregroundStyle(MainTheme.muted)
        }
        // The window tints controls with the accent; this one stays as quiet as the step labels.
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().tint(MainTheme.muted)
        .padding(.horizontal, 10).frame(height: Self.height)
        .contentShape(Rectangle())
        .accessibilityLabel(L10n.text("界面语言", "Interface language"))
    }
}

extension View {
    package func mainCard(tinted: Bool = false) -> some View {
        background(
            tinted ? MainTheme.soft : MainTheme.panel,
            in: RoundedRectangle(cornerRadius: 14)
        )
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(MainTheme.line))
    }
}

/// Connecting an AI subscription from Home or Settings, one step at a time.
enum SubscriptionConnect: Equatable {
    /// The subscription list.
    case choosing
    /// An explicit subscription choice sets both roles after the connection succeeds.
    case select(ExecutorsSnapshot.ID)
    /// Home can ask to renew just one of two independently configured agents.
    case signIn(ExecutorsSnapshot.ID)

    var selectionOnSuccess: ExecutorsSnapshot.ID? {
        guard case .select(let id) = self else { return nil }
        return id
    }
}
