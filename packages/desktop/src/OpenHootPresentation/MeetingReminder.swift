import Foundation
import OpenHootInterface

/// One invitation per continuous use of input by an app. All times are monotonic uptime.
package struct MeetingReminder {
    @MainActor package static func canShow(overlay: ActivityOverlayModel, dictation: DictationModel) -> Bool {
        overlay.connected && overlay.core.supportsMeeting == true && overlay.core.capture == .off
            && !overlay.capturing && !dictation.visible && !overlay.confirmingConnectorAction && !overlay.busy
    }

    package struct Offer: Equatable {
        package let id = UUID()
        package let owner: String
        package static let duration: TimeInterval = 20
        fileprivate var budget = duration
        fileprivate var resumed: TimeInterval?

        package var paused: Bool { resumed == nil }

        package func remaining(at now: TimeInterval) -> TimeInterval {
            max(0, budget - max(0, now - (resumed ?? now)))
        }
    }

    private struct Call {
        // nil means the invitation was handled, including by a manual start in Meetings.
        var eligibleAt: TimeInterval?
        var snoozed = false
        var missingSince: TimeInterval?
    }

    private var calls: [String: Call] = [:]
    private static let confirmationDelay: TimeInterval = 1
    private static let endGrace: TimeInterval = 5
    package private(set) var offer: Offer?

    package init() {}

    // A failed read cannot complete the confirmation delay or the end grace period.
    // Keep explicit snoozes and the user's decision about any existing invitation.
    package mutating func unavailable() {
        for (owner, call) in calls {
            if call.eligibleAt != nil && !call.snoozed {
                calls[owner] = nil
            } else {
                calls[owner]?.missingSince = nil
            }
        }
    }

    package mutating func sample(
        _ active: Set<String>, at now: TimeInterval, available: Bool = true, recording: Bool = false,
        preferred: Set<String> = []
    ) {
        // A short gap can be the same call switching devices or restarting an audio service.
        for (owner, call) in calls {
            if let lost = call.missingSince, now - lost >= Self.endGrace {
                calls[owner] = nil
            } else if active.contains(owner) {
                if call.missingSince != nil, let eligible = call.eligibleAt {
                    calls[owner]?.eligibleAt = max(eligible, now + Self.confirmationDelay)
                }
                calls[owner]?.missingSince = nil
            } else if call.missingSince == nil {
                calls[owner]?.missingSince = now
            }
        }
        for owner in active where calls[owner] == nil {
            calls[owner] = Call(eligibleAt: now + Self.confirmationDelay)
        }
        if recording {
            suppress()
            return
        }
        if let offer {
            if offer.remaining(at: now) <= 0 {
                dismiss(id: offer.id)
            } else if !active.contains(offer.owner) || !available {
                self.offer = nil
            }
        }
        guard available, offer == nil else { return }
        // Keep the selected source stable even if the process list changes order.
        func rank(_ id: String) -> (Int, String) {
            if preferred.contains(id) { return (0, id) }
            return (CallSnapshot.browsers.contains(id) ? 2 : 1, id)
        }
        let ranked = active.sorted { rank($0) < rank($1) }
        if let owner = ranked.first(where: { (calls[$0]?.eligibleAt ?? .infinity) <= now }) {
            // Consumed even if input briefly drops or the user starts dictating.
            // Only an explicit snooze schedules a second invitation for this call.
            calls[owner] = Call()
            offer = Offer(owner: owner, resumed: now)
        }
    }

    package mutating func pause(_ paused: Bool, id: UUID, at now: TimeInterval) {
        guard let current = offer, current.id == id, current.paused != paused else { return }
        let left = current.remaining(at: now)
        guard left > 0 else { return dismiss(id: id) }
        offer?.budget = left
        offer?.resumed = paused ? nil : now
    }

    package mutating func dismiss(id: UUID) {
        guard offer?.id == id else { return }
        suppress(preservingSnoozes: true)
    }

    package mutating func snooze(id: UUID, at now: TimeInterval) {
        guard let current = offer, current.id == id else { return }
        suppress(preservingSnoozes: true)
        calls[current.owner] = Call(eligibleAt: now + 120, snoozed: true)
    }

    // Invalidate outstanding UI and snoozes. Require a confirmed end before another invitation.
    package mutating func sleep() {
        suppress()
    }

    private mutating func suppress(preservingSnoozes: Bool = false) {
        for (owner, call) in calls where !preservingSnoozes || !call.snoozed {
            calls[owner] = Call(missingSince: call.missingSince)
        }
        offer = nil
    }
}
