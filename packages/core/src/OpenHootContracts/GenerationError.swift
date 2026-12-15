import Foundation

package enum GenerativeUIError: LocalizedError, Equatable {
    case emptyAPIKey
    case emptyResultText
    case operationInProgress
    case message(String)
    case problem(CoreProblem)

    package var errorDescription: String? {
        switch self {
        case .emptyAPIKey: return "请提供非空 OpenRouter API Key。"
        case .emptyResultText: return "请提供要展示的结果文本。"
        case .operationInProgress: return "当前操作尚未结束，请等待或先取消。"
        case .message(let message): return message
        case .problem(let problem): return problem.legacyText
        }
    }
}
