# Permissions and text insertion

OpenHoot opens Accessibility and Screen & System Audio Recording directly in System Settings. It leaves the native recording prompt for a confirmed repair. When the selected pane opens, the [drag guide](../../../packages/desktop/src/OpenHootViews/PermissionDragGuide.swift) points to the permission list. Dragging anywhere in the app row supplies the running copy of OpenHoot. If the app is already listed, turn on its switch. Hover over the guide to reveal **Hide guide** or use **Back to OpenHoot** to return to the same OpenHoot window.

The arrow moves toward the list until a drag begins. It stays still with Reduce Motion enabled. A click alone never starts a drag. Releasing the pointer restores the row and restarts permission checks even if System Settings is still processing the drop. Wait for AppKit to finish before starting another drag. The guide offers **+** as another way to add the app during this wait. Cancelling a drag restores the invitation. After a drop, check the switch and confirm any macOS prompt. The permission controls refresh while the person changes a switch, on return to the app and when the controls appear. Dropping the app alone does not complete authorization.

[SystemPermissions](../../../packages/desktop/src/OpenHootDesktop/SystemPermissions.swift) checks the microphone and Accessibility for dictation. Voice Assistant setup also requires **Screen & System Audio Recording** for active window screenshots. This permission also covers system audio. Show when a permission change requires reopening OpenHoot. [OpenHoot Dev](../../../BUILD.md#daily-development) has its own macOS identity.

macOS can retain an enabled switch for an older signing identity. During setup, after a visit to System Settings leaves access blocked, Control-click **Open screen recording settings** to find **Request again…**. The same action is available in **Settings → Permissions** after setup. It requires confirmation, then checks both the running app and a fresh launch before resetting the current bundle’s screen recording decision. A working grant or an inconclusive check prevents the reset. OpenHoot asks macOS for access again and leaves approval to the user.

## Voice Assistant

Voice Assistant remembers the active app and field on the first press, before any microphone prompt. Double presses, holds and delayed single taps keep that destination. If the app changes, OpenHoot skips reading the new app’s screen. Secure input blocks automatic insertion of a spoken reply.

[TextInsertion](../../../packages/desktop/src/OpenHootDesktop/TextInsertion.swift) uses one short Accessibility query to identify the control for Voice Assistant. It checks the role, subrole and focus in the background. A direct write requires a complete chain of parent controls up to a native window or application, with no web content markers. It replaces the selection in the original control and checks the resulting length and cursor position. A spoken reply never triggers a paste shortcut, even when an editor does not support direct writes.

When a browser initially reports only the page, Voice Assistant gives it up to 500 ms to expose its controls and checks once more for screen context. OpenHoot follows the control’s parent chain through embedded frames to verify that it belongs to the original page. It repeats this check before sending the text and again before sending the image. The retry never changes the insertion target.

## Dictation

OpenHoot checks for sensitive input when dictation starts. For a double tap that starts dictation, the check runs on the second press. A sensitive or unknown field at that point keeps the capture out of polish, History and statistics even if an ordinary field later gains focus. If the paste destination is sensitive or unknown, OpenHoot also skips History and statistics for that result.

[Ordinary dictation](../../../packages/desktop/src/OpenHootDesktop/DictationPaste.swift) follows the keyboard focus when the text is ready. Inside OpenHoot it can edit the active text view directly. In other apps it sends one system-wide **⌘V**. This lets custom editors accept dictation even when Accessibility cannot identify a text box. Switching apps or fields can redirect the paste. OpenHoot attempts the shortcut even under secure input. macOS or the receiving app may reject it.

OpenHoot treats apps that register HTTP or HTTPS links as browsers. Web pages can receive paste events even when no editor is active. For these apps, OpenHoot queries the focused control separately and requires evidence of an editor before posting the shortcut. If only the page has focus, OpenHoot leaves a private copy for the user to paste manually. Other apps can receive a private paste without a recognized editor. The last focus check and the keystroke are separate, so a last-moment change can still redirect the paste.

Before borrowing the clipboard for an automatic paste, OpenHoot saves each readable format. If an item has no readable format, it leaves the clipboard untouched and skips the shortcut. Otherwise it puts the transcript on this Mac’s clipboard and waits 60 ms. [PasteShortcut](../../../packages/desktop/src/OpenHootDesktop/PasteShortcut.swift) finds the V key for the active keyboard layout with Command held. It presses Command, taps V, holds Command for 100 ms and releases it.

After another 60 ms OpenHoot restores the saved formats if the clipboard is unchanged. OpenHoot neither waits for a clipboard read nor retries the paste. A slow app may read the previous contents after restoration. If the clipboard changes while OpenHoot sends the shortcut or waits to restore it, OpenHoot keeps the newer copy and shows **Check whether the text was pasted**. If it cannot send the shortcut, it can leave a private copy for manual pasting.

Use a disposable TextEdit document to verify insertion, cancellation and the clipboard fallback. The [live text setting](../../guides/usage.md#live-text) applies to all fields, including password fields. A previous opt-in that excluded password fields does not enable this setting. Check that turning it on leaves sensitive dictation out of history and polish. Never test with a real password.

[User guide](../../guides/usage.md#permissions) · [Validation](../../guides/validation.md)
