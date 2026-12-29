import OpenHootClient
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// Settings: one page of rows, and a page of its own for each choice of model or subscription.
extension MainWindowView {
    var settingsPage: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: PageMetrics.titleGap) {
                    if state.settingsPage == .main {
                        PageHeader(title: MainSection.settings.title)
                        MainSettingsView(
                            model: model, inputs: inputDevices.snapshot, hotkey: hotkey,
                            speechModels: speechModels, intentModels: intentModels, openDebug: openDebug,
                            permissions: permissions,
                            launchAtLogin: launchAtLogin, openPage: { state.settingsPage = $0 })
                    } else {
                        SettingsBreadcrumb(title: state.settingsPage.title) {
                            state.settingsPage = .main
                            // Back to the rows the page was opened from, once they are laid out again.
                            Task { proxy.scrollTo(MainSettingsView.modelsID, anchor: .top) }
                        }
                        settingsSubpage.frame(maxWidth: 880, alignment: .leading)
                    }
                }
                .padding(.horizontal, MainTheme.pageInset)
                .padding(.top, PageMetrics.top).padding(.bottom, MainTheme.pageInset)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Every page opens at its top.
            .id(state.settingsPage)
            .onChange(of: state.revealUpdates, initial: true) {
                if state.revealUpdates {
                    proxy.scrollTo("app-updates", anchor: .center)
                    state.revealUpdates = false
                }
            }
        }
    }

    @ViewBuilder private var settingsSubpage: some View {
        switch state.settingsPage {
        case .main:
            EmptyView()
        case .transcription:
            TranscriptionModelSettings(models: speechModels)
        case .intentDetection:
            IntentModelSettingsView(models: intentModels)
        case .taskExecution:
            TaskModelSettingsView(overlay: model, fetchCatalog: intentModels.fetchCatalog, send: send)
        case .subscription:
            SubscriptionSettingsView(
                snapshot: model.currentExecutors, traces: agents.found,
                inUse: subscriptionInUse, use: useSubscription,
                connect: { connecting = .select($0) }
            )
            // Discover local installations here. Check the CLI only when connecting.
            .onAppear { agents.refresh() }
        }
    }
}
