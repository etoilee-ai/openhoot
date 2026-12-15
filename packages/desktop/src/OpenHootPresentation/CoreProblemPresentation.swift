import OpenHootContracts
import OpenHootInterface

extension CoreProblem {
    /// Resolved at display time, so switching languages rewords notices already on screen.
    package var appText: AppText {
        AppText(
            CoreProblemText.text(code: code, params: params, previous: previous == true, language: .chinese),
            CoreProblemText.text(code: code, params: params, previous: previous == true, language: .english))
    }
}

/// A text field the core wrote: its code when the core sent one, otherwise the text as written
/// (an older core, or an agent's own words).
package enum CoreText {
    package static func text(_ text: String?, _ problem: CoreProblem?) -> AppText? {
        problem?.appText ?? text.map(AppText.init(verbatim:))
    }

    package static func joined(_ problems: [CoreProblem]) -> AppText {
        AppText(
            problems.map { $0.appText.chinese }.joined(separator: "；"),
            problems.map { $0.appText.english }.joined(separator: " "))
    }
}

extension CoreState {
    /// Every current notice; nil when there is none.
    package var problemText: AppText? {
        problems.isEmpty ? error.map(AppText.init(verbatim:)) : CoreText.joined(problems)
    }

    /// Notices that were not in `previous`. Coded notices compare by code and parameters, so a
    /// retry counter that moves on is a new notice and a repeated one is not.
    package func newProblemNotice(comparedTo previous: CoreState) -> AppText? {
        guard !problems.isEmpty else {
            return newErrorNotice(comparedTo: previous).map(AppText.init(verbatim:))
        }
        let seen = Set(previous.problems)
        let added = problems.filter { !seen.contains($0) }
        return added.isEmpty ? nil : CoreText.joined(added)
    }
}

extension TaskSnapshot {
    /// Speech related to a question can amend the request as well as answer it.
    package func followUpLine(in language: AppLanguage = AppPreferences.language()) -> String? {
        if let spokenFollowUp {
            return L10n.text("补充：\(spokenFollowUp)", "Follow-up: \(spokenFollowUp)", language: language)
        }
        if let clarificationAnswer {
            return L10n.text(
                "已收到回答：\(clarificationAnswer)", "Answer received: \(clarificationAnswer)", language: language)
        }
        return nil
    }

    /// `summary` in the interface language when the core wrote it with a code.
    package func summaryText(in language: AppLanguage = AppPreferences.language()) -> String? {
        CoreText.text(summary, summaryProblem)?.text(in: language)
    }

    package func dispatchLine(in language: AppLanguage = AppPreferences.language()) -> String {
        CoreText.text(dispatchText, dispatchProblem)?.text(in: language) ?? dispatchText
    }

    package func resultErrorText(in language: AppLanguage = AppPreferences.language()) -> String? {
        CoreText.text(resultError, resultProblem)?.text(in: language)
    }

    /// `progress` in the interface language when the core wrote it with a code; an agent's own
    /// line as written.
    package func progressLine(in language: AppLanguage = AppPreferences.language()) -> String? {
        progress.flatMap { CoreText.text($0, progressProblem)?.text(in: language) }
    }
}

extension ExecutorsSnapshot {
    /// `storageError` in the interface language when the core wrote it with a code.
    package func storageErrorText(in language: AppLanguage = AppPreferences.language()) -> String? {
        CoreText.text(storageError, storageProblem)?.text(in: language)
    }
}
