import CoreFoundation
import Foundation

import struct OpenHootContracts.CoreProblem

/// Detector response rejection is distinct from a failed HTTP request or invalid task fields.
package enum DetectionResponseFailure: String, Error, CaseIterable {
    case maxOutputTokens = "max_output_tokens"
    case contentFilter = "content_filter"
    case providerError = "provider_error"
    case incompleteResponse = "incomplete_response"
    case unexpectedStatus = "unexpected_status"
    case unexpectedOutput = "unexpected_output"
    case missingFinalAnswer = "missing_final_answer"
    case multipleFinalAnswers = "multiple_final_answers"
    case incompleteMessage = "incomplete_message"
    case refusal
    case invalidFinalAnswer = "invalid_final_answer"
    case invalidResponse = "invalid_response"
    case invalidJSON = "invalid_json"

    package var message: String { problem.legacyText }

    /// A malformed answer worth asking for again: the output limit, a missing or duplicate final
    /// answer, or invalid JSON. Refusals, filtering, provider errors and other shapes are not.
    package var retryable: Bool {
        switch self {
        case .maxOutputTokens, .missingFinalAnswer, .multipleFinalAnswers, .invalidJSON: true
        default: false
        }
    }

    /// The coded notice for this rejection; its text is the sentence the detection notice shows.
    package var problem: CoreProblem {
        switch self {
        case .maxOutputTokens:
            CoreProblem(
                "model.output_limit",
                text: "模型输出达到上限，转写已保留 / Model output limit reached; transcript retained.")
        case .contentFilter, .refusal:
            CoreProblem(
                "model.refused",
                text: "模型拒绝或过滤了响应，转写已保留 / Model response refused or filtered; transcript retained.")
        case .multipleFinalAnswers:
            CoreProblem(
                "model.multiple_answers",
                text: "模型返回多个最终答案，转写已保留 / Multiple final answers; transcript retained.")
        case .missingFinalAnswer:
            CoreProblem(
                "model.missing_answer",
                text: "模型没有返回最终答案，转写已保留 / Missing final answer; transcript retained.")
        case .incompleteResponse, .incompleteMessage:
            CoreProblem(
                "model.incomplete_response",
                text: "模型响应未完成，转写已保留 / Incomplete model response; transcript retained.")
        case .providerError:
            CoreProblem(
                "model.provider_error",
                text: "模型供应商返回错误，转写已保留 / Model provider error; transcript retained.")
        case .invalidJSON:
            CoreProblem(
                "model.invalid_json",
                text: "模型返回无效 JSON，转写已保留 / Invalid model JSON; transcript retained.")
        default:
            CoreProblem(
                "model.invalid_response",
                text: "模型响应格式无效，转写已保留 / Invalid model response; transcript retained.")
        }
    }

    package static func content(_ value: [String: Any]) throws -> String {
        if let diagnostics = value["detection_diagnostics"] as? [String: Any],
            let reason = diagnostics["reason"] as? String
        {
            throw Self(rawValue: reason) ?? .invalidResponse
        }
        let choice = (value["choices"] as? [[String: Any]])?.first
        if choice?["finish_reason"] as? String == "length" { throw Self.maxOutputTokens }
        guard choice?["finish_reason"] as? String == "stop",
            let message = choice?["message"] as? [String: Any],
            let content = message["content"] as? String
        else { throw Self.invalidResponse }
        return content
    }

    package static func details(_ value: [String: Any]) -> [String: Any] {
        var result: [String: Any] = [:]
        let choice = (value["choices"] as? [[String: Any]])?.first
        if let finish = choice?["finish_reason"] as? String {
            result["finishReason"] = String(finish.prefix(128))
        }
        if let diagnostics = value["detection_diagnostics"] as? [String: Any] {
            for (source, target) in [
                "status": "providerStatus", "incomplete_reason": "incompleteReason",
            ] {
                if let text = diagnostics[source] as? String {
                    result[target] = String(text.prefix(128))
                }
            }
            if let error = diagnostics["error"] as? [String: Any] {
                let code: String?
                if let text = error["code"] as? String {
                    code = text
                } else if let number = error["code"] as? NSNumber,
                    CFGetTypeID(number) != CFBooleanGetTypeID()
                {
                    code = number.stringValue
                } else {
                    code = nil
                }
                if let code { result["providerErrorCode"] = String(code.prefix(128)) }
            }
        }
        return result
    }
}
