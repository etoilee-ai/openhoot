# First launch

[OnboardingView](../../../packages/desktop/src/OpenHootViews/OnboardingView.swift) opens inside the main window on a fresh installation. The step indicator, interface language and local model controls remain available throughout setup. Wide windows show the instructions beside the demonstration. In smaller windows the instructions and examples scroll while the navigation buttons stay visible.

## Three steps

1. **Dictation** shows text entering a field. Practice the configured dictation shortcut, change it or reset it. After the user grants Microphone access, request Accessibility on the same step. The Accessibility guide uses the current copy of OpenHoot, including OpenHoot Dev.
2. **Voice Assistant** demonstrates speaking a translation, translating selected text and sorting a spreadsheet with the top three rows highlighted. The examples loop and can be selected individually. Reduce Motion shows still results. The key and two dots show a double-tap. This step shows and requests only optional Screen & System Audio Recording, even if the user skipped Dictation permissions. The first shortcut attempt or a click on **Open Settings** opens the corresponding pane directly with a drag guide. Leaving practice dismisses its drag guide and stops pending requests from opening System Settings.
3. **Connect your AI subscription** shows the Claude and ChatGPT choices. Skipped permissions appear on the Home checklist. They never block subscription setup. Check the installed tools and their sign-in status once when the helper is ready. Prefer a signed-in tool unless the person already selected a row. **Get started** uses an available agent or offers its existing sign-in flow. OpenHoot never installs an agent. A successful connection selects the agent for both intent detection and execution. Cancelling preserves the previous settings. **Set up later** opens Home even without a model, permissions or subscription.

The practice steps offer **Skip** until tried or authorized, then **Continue**. Back goes to the previous step. [OnboardingFlow](../../../packages/desktop/src/OpenHootPresentation/OnboardingFlow.swift) stores only the current step for the next launch. Completing or deferring setup clears the step and keeps the existing completion flag. Existing users keep their shortcuts and do not repeat setup.

## Practice and privacy

[Practice](../../../packages/desktop/src/OpenHootApp/OnboardingPractice.swift) runs only in the active setup window. Its microphone session drives the level animation and listening indicator. The demos use scripted examples. Practice never sends audio to the helper, transcribes speech, reads screen content, inserts text, adds history or dispatches work. Esc, changing steps and losing focus stop listening. A delayed shortcut release cannot start a real capture when setup ends.

Preview and stable releases offer a checkbox above the last step’s buttons. Sharing starts off. Preserve the choice across navigation and apply it only when setup ends. See [optional sharing](../../guides/usage.md#optional-usage-sharing).

## Local models

At first launch, the app checks installed models and the local Hugging Face cache before downloading missing recommendations from Hugging Face. Show speech progress on all three steps. Click the badge to change models, cancel, resume or retry. **Show more** lists alternative models.

The app verifies and activates speech before starting optional polish. A failed or cancelled speech installation stops the sequence. Show **Speech model ready** while polish continues in the background. After an interruption, resume the matching setup download on the next launch, even after **Set up later**. A cancellation or a different model choice ends that automatic retry.

## Home

[Finish setting up](../../../packages/desktop/src/OpenHootViews/HomeSetupCard.swift) lists three items in order. The model row offers direct download, activation or retry alongside the picker. Permissions request the next missing grant or offer to reopen the app. A skipped screen recording grant stays on the checklist without blocking dictation or Voice Assistant. The subscription opens the selection or sign-in dialog. Optional polish and usage sharing never count as missing. Dictation does not require an agent. The Voice Assistant shortcut also checks the selected task model and both agent roles.

The checklist replaces the idle stage while setup is unfinished. A pending agent check alone does not open it. After the last item becomes ready, **Got it** dismisses the checklist. A missing requirement brings it back. An active capture always keeps its stage.

Signing back in from Home preserves separate agents for intent detection and execution. Choosing a subscription explicitly sets both roles.

If the helper is already recording when setup ends, Home shows the latest capture state. **Stop** ends that recording without opening another microphone. Only the connection that started the recording can supply its audio.

Home disables **Stop** while the helper finishes a recording. Once the microphone is free, the menu and shortcut can start another Voice Assistant request while the previous result is being prepared. A pending dictation still waits for its text. Each new recording has its own **Stop** action.

## Review the screens

[Offscreen view tests](../../../tests/OpenHootAppTests/OnboardingViewTests.swift) exercise both layouts, each example and the Home checklist using temporary settings. Follow the [validation guide](../../guides/validation.md#offline-app) to render the screens locally.
