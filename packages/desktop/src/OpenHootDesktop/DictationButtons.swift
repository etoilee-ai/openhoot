import Foundation
import Observation
import OpenHootInterface

/// macOS reports the same signal for matching controls on different devices.
package enum DictationButton: Int, CaseIterable, Sendable {
    case mouse4 = 4
    case mouse5, mouse6, mouse7, mouse8
    case f13 = 13
    case f14, f15, f16, f17, f18, f19, f20

    package var title: String {
        keyCode == nil ? L10n.text("鼠标键 \(rawValue)", "Mouse \(rawValue)") : "F\(rawValue)"
    }

    var keyCode: UInt16? { rawValue < 13 ? nil : KeyName.functionKeyCode(rawValue) }

    static func mouse(number: Int64) -> Self? {
        guard (3...7).contains(number) else { return nil }
        return Self(rawValue: Int(number) + 1)
    }

    var shortcut: CaptureShortcut? { keyCode.map { .combination(keyCode: $0, modifiers: []) } }
}

package enum ButtonBehavior: Int, CaseIterable, Sendable {
    case hold = 0
    case quick = 300
    case standard = 500
    case slow = 800
    case toggle = -1

    func finishes(afterMilliseconds duration: Int) -> Bool {
        self != .toggle && duration >= rawValue
    }
}

@MainActor @Observable
package final class DictationButtons {
    package enum Action: Equatable { case begin, finish, cancel }
    @ObservationIgnored package var perform: ((Action) -> Bool)?
    @ObservationIgnored private let defaults: UserDefaults
    package private(set) var bindings: [DictationButton: ButtonBehavior] = [:]
    package var buttons: [DictationButton] { DictationButton.allCases.filter { bindings[$0] != nil } }
    package internal(set) var problems: [DictationButton: AppText] = [:]
    package private(set) var testing = false
    package private(set) var sample: (button: DictationButton, milliseconds: Int?)?
    package private(set) var ownsCapture = false
    private var held: (button: DictationButton, time: TimeInterval, ending: Bool)?
    private var lastUp: [DictationButton: TimeInterval] = [:]
    @ObservationIgnored private var watchdog: Task<Void, Never>?

    @ObservationIgnored private let holdLimit: Duration
    @ObservationIgnored private(set) var generation = 0

    init(defaults: UserDefaults, holdLimit: Duration = .seconds(60)) {
        self.holdLimit = holdLimit
        self.defaults = defaults
        let saved = defaults.dictionary(forKey: AppPreferences.dictationButtonsKey) ?? [:]
        for button in DictationButton.allCases {
            if let value = saved[String(button.rawValue)] as? Int {
                bindings[button] = ButtonBehavior(rawValue: value)
            }
        }
    }

    func configure(_ button: DictationButton, behavior: ButtonBehavior?) {
        guard !ownsCapture else { return }
        generation += 1
        resetPress()
        sample = nil
        bindings[button] = behavior
        if bindings.isEmpty { testing = false }
        defaults.set(
            Dictionary(uniqueKeysWithValues: bindings.map { (String($0.key.rawValue), $0.value.rawValue) }),
            forKey: AppPreferences.dictationButtonsKey)
    }

    package func setTesting(_ enabled: Bool) {
        guard !ownsCapture else { return }
        generation += 1
        testing = enabled
        sample = nil
        resetPress()
    }

    func receive(_ button: DictationButton, down: Bool, at now: TimeInterval) {
        guard let behavior = bindings[button], problems[button] == nil else { return }
        if down {
            guard held == nil, now - (lastUp[button] ?? -.infinity) >= ShortcutTiming.bounce else { return }
            held = (button, now, ownsCapture)
            if testing {
                sample = (button, nil)
            } else if !ownsCapture {
                ownsCapture = perform?(.begin) == true
            }
            // A peripheral can disappear without sending key-up. Never paste on timeout.
            watchdog = Task { [weak self, holdLimit] in
                try? await Task.sleep(for: holdLimit)
                if !Task.isCancelled { self?.interrupt() }
            }
        } else {
            guard let held, held.button == button, now >= held.time else { return }
            let milliseconds = Int(((now - held.time) * 1000).rounded())
            lastUp[button] = now
            resetPress()
            if testing {
                sample = (button, milliseconds)
            } else if ownsCapture, held.ending || behavior.finishes(afterMilliseconds: milliseconds) {
                end(.finish)
            }
        }
    }

    private func resetPress() {
        held = nil
        watchdog?.cancel()
        watchdog = nil
    }

    package func captureEnded() {
        generation += 1
        ownsCapture = false
        resetPress()
    }

    /// Only a held mouse button depends on this tap for its release. Carbon and
    /// latched dictation remain usable when the mouse tap is re-enabled.
    func mouseTapDisabled() {
        guard let held, held.button.keyCode == nil else {
            generation += 1
            return
        }
        interrupt()
    }

    func interrupt() {
        if ownsCapture { end(.cancel) } else { captureEnded() }
        sample = nil
    }

    private func end(_ action: Action) {
        captureEnded()
        _ = perform?(action)
    }
}
