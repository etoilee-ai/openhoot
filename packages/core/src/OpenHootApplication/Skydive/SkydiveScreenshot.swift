import Foundation
import OpenHootContracts

/// One contiguous, bounded transfer for the current session, command and call.
struct SkydiveScreenshotTransfer {
    enum Progress: Equatable {
        case incomplete
        case complete(Data)
        case invalid
    }
    private var png = Data()
    private var expected: Int?
    private(set) var evidence: String?
    private(set) var workspace = false

    mutating func append(_ part: Data, offset: Int, total: Int, evidence: String? = nil, workspace: Bool = false)
        -> Progress
    {
        guard offset == 0 || workspace == self.workspace, !workspace || total <= SkydiveRequest.maximumWorkspaceBytes,
            evidence == nil || (offset == 0 && (evidence?.utf8.count ?? 0) <= 8192),
            (1...SkydiveRequest.maximumScreenshotBytes).contains(total),
            expected == nil || expected == total, offset == png.count, offset < total,
            part.count == min(SkydiveRequest.screenshotChunkBytes, total - offset)
        else { return .invalid }
        if offset == 0 {
            self.evidence = evidence
            self.workspace = workspace
        }
        expected = total
        png.append(part)
        return png.count == total ? .complete(png) : .incomplete
    }
}

extension SkydiveAction {
    var isScreenshot: Bool { target == "desktop_screenshot" }

    var savesScreenshot: Bool {
        guard isScreenshot, let arguments,
            let fields = try? JSONSerialization.jsonObject(with: arguments) as? [String: Any]
        else { return false }
        return fields["output_path"] != nil
    }
}
