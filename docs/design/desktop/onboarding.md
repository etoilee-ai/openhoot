# First launch

[OnboardingView](../../../packages/desktop/src/OpenHootViews/OnboardingView.swift) opens inside the main window on a fresh installation. The top bar shows the current step, model progress and the interface language menu. The main window uses a light appearance in black, white and neutral greys, with black buttons. One muted blue is kept for the particles, links and items waiting for the person. The island and dictation capsule keep their dark backgrounds in the app and the demo. A white pane holds the instructions and actions. The illustration or subscription choices fill the pale grey-blue pane beside it. Both panes remain visible at the minimum window size.

## Four steps

The two shortcut practice steps each show one primary action. Permission rows report status. The keycap in the instructions always shows the configured shortcut in dark text on a pale background. Practicing is optional. Show the action for the first missing permission in order. Show **Continue** only when the running app has all permissions required so far. A successful practice attempt, a drop into System Settings or a grant pending a restart cannot advance setup.

1. **Choose your dictation language** offers **English** and **Chinese**. On a fresh install, preselect Chinese when Chinese is the first macOS language and English otherwise. Keep edits separate from the active download until the user clicks **Next**. Move to the first permission screen without waiting for the model.
2. **Try Dictation** shows a [keyboard](../../../packages/desktop/src/OpenHootViews/ShortcutKeyboard.swift) with the configured key outlined. Only the illustration lights up blue on a press. It stays lit through a hold and gives a brief flash for a quick tap. Changing the shortcut updates both panes. The shortcut and the main button request the same missing permission. Granting microphone access updates the button. Wait for another click or shortcut before opening Accessibility. Granting access does not start practice. Offer **Allow microphone**, then **Open Accessibility settings**. The [drag guide](accessibility.md) uses the running copy of OpenHoot, including OpenHoot Dev. Once both permissions are active, the user can continue.
3. **Voice Assistant** offers **Speak & translate**, **Translate selection** and **Computer Use**. The last demo sorts a spreadsheet and highlights the top three rows. The examples loop and can be selected individually. Reduce Motion shows still results. The Voice Assistant shortcut or **Open screen recording settings** opens Screen & System Audio Recording. If macOS requires OpenHoot to reopen, offer **Reopen to apply** and resume on step 3. Check all three permissions again before allowing the user to continue.
4. **Connect your AI subscription** shows the Claude and ChatGPT choices. Check the installed tools and their sign-in status once when the helper is ready. Prefer a signed-in tool unless the person already selected a row. **Get started** uses an available agent or offers its existing sign-in flow. OpenHoot never installs an agent. A successful connection selects the agent for both intent detection and execution. Cancelling preserves the previous settings. **Set up later** defers only the subscription and opens Home.

**Back** returns to the previous step. Leaving a practice step dismisses its drag guide and stops pending requests from opening System Settings. [OnboardingFlow](../../../packages/desktop/src/OpenHootPresentation/OnboardingFlow.swift) saves the current step for the next launch. After an update, resume unfinished setup on the same screen and honor permissions already in effect. Finishing setup clears the saved step and marks setup complete, including when the user defers the subscription. Existing users keep their shortcuts and do not repeat setup.

## Practice and privacy

[Practice](../../../packages/desktop/src/OpenHootApp/OnboardingPractice.swift) runs only in the active setup window. Its microphone session drives the level animation and listening indicator. The demos use scripted examples. Practice never sends audio to the helper, transcribes speech, reads screen content, inserts text, adds history or dispatches work. Esc, changing steps and losing focus stop listening. A delayed shortcut release cannot start a real capture when setup ends.

Preview and stable releases preselect the sharing checkbox above the last step’s buttons on first launch. Remember a cleared checkbox when the user goes back or quits before finishing. Storing this draft never activates sharing. Apply the choice only when the user finishes setup or chooses **Set up later**. Updates preserve the saved setting. See [optional sharing](../../guides/usage.md#optional-usage-sharing).

## Local models

On first launch, start preparing the recommended models for the system language immediately. Check installed models and the local Hugging Face cache before downloading missing files. If **Next** confirms a different language, stop the previous setup download and prepare the new recommendations using any matching files. Otherwise, leave the download running. Changing the interface language has no effect on model selection.

Show speech progress on all four steps. The progress display has no action or popover. After setup, use Home or Settings to change models, cancel, resume or retry. **Show more** lists alternative models.

The app verifies and activates speech before starting optional polish. A failed or cancelled speech installation stops the sequence. Show **Speech model ready** while polish continues in the background. After an interruption, resume the matching setup download on the next launch, even after **Set up later**. A cancellation or a different model choice ends that automatic retry.

## Home

[Finish setting up](../../../packages/desktop/src/OpenHootViews/HomeSetupCard.swift) lists two items in order: the speech model and the permissions. The model row offers direct download, activation or retry alongside the picker. If a permission is revoked after setup, Home offers to restore access or reopen the app. Missing screen recording access keeps Voice Assistant setup incomplete until the grant takes effect. Microphone-only dictation remains available. The AI subscription is optional. Until one is connected, the Voice Assistant card offers **Connect**, **Sign in** or **Retry** in place of its shortcut. The line beside the title says how to dictate. The button opens the selection or sign-in dialog, and pressing the shortcut says what to connect. A missing subscription, optional polish and usage sharing never count as missing. Dictation does not require an agent. The Voice Assistant shortcut also checks the selected task model and both agent roles.

![Home without an AI subscription. Dictation shows its shortcut and Voice Assistant offers Connect.](../../images/home-without-subscription.png)

The checklist replaces the idle stage when a setup item needs attention. Home waits for the first permission reading. Routine speech model verification and the state of the subscription do not open the checklist. An active capture always keeps its stage.

When the last outstanding item becomes ready, **Got it** dismisses **All set**. OpenHoot remembers this choice across window closures and app restarts, separately from first-launch setup. A missing model, a failed check or a revoked permission still brings back the repair actions. After the repair, Home returns to the idle stage without asking for another acknowledgement.

Signing back in from Home preserves separate agents for intent detection and execution. Choosing a subscription explicitly sets both roles.

Start Voice Assistant with the shortcut or the island’s context menu. During a recording, choose **Stop** in the navigation bar to end it. If the helper is already recording when setup ends, Home shows the latest capture state. **Stop** ends that recording without opening another microphone. Only the connection that started the recording can supply its audio.

While recording, Home keeps one layout. The title, microphone and shortcuts stay in place. The field gathers into a sphere that swells with the voice. When the first words arrive, the sphere opens into a row of thin bars. The bars move left, one for every 60 ms, and grow with the microphone’s loudness. Under it are the newest two lines of the transcript, kept short even in a wide window, and the newest task. A new line comes in from below and moves the others up. **View full transcript** opens every sentence and task as a page, which follows the newest words. **Back to live** returns. A link from a task to its words opens the same page at that sentence.

While Voice Assistant processes a request, Home shows **Thinking** and **Stop** disappears. You can start another request with the shortcut or menu. While dictation finishes, Home shows **Finishing** and **Stop** stays visible but disabled. Wait for the text before starting another recording.

The recording's length moves out of the title and reads **Recorded 0:45**. A light passes over the status. Before any words arrive, the sphere spreads back into the field and the same light crosses it. Above words, the bars settle into a row of dots and the light crosses that row. With Reduce Motion nothing moves.

## Review the screens

[Offscreen view tests](../../../tests/OpenHootAppTests/OnboardingViewTests.swift) exercise both layouts, each example and the Home checklist using temporary settings. Follow the [validation guide](../../guides/validation.md#offline-app) to render the screens locally.
