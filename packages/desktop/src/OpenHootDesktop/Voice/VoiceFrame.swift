import CoreGraphics
import Foundation
import ImageIO
import OpenHootConnectorContracts

/// A visual hint can reduce the transmitted image. The original, full view is
/// still the only authority for focus, geometry, input and change detection.
struct VoiceFrame: Sendable {
    let source: LocalToolPicture.View
    let jpeg: Data
    private let region: SteeringRegion
    private let original: Data

    func matches(_ picture: LocalToolPicture, in area: SteeringRegion) -> Bool {
        source == picture.view && area == region && original == picture.data
    }

    /// A terminal answer has no subsequent key preflight. Compare the current
    /// interactive area locally before reporting a result from a full image.
    @concurrent
    static func unchanged(_ prior: LocalToolPicture, _ current: LocalToolPicture, region: SteeringRegion?) async throws
        -> Bool
    {
        func decode(_ picture: LocalToolPicture) throws -> WindowSignal {
            guard let source = CGImageSourceCreateWithData(picture.data as CFData, nil),
                let image = CGImageSourceCreateImageAtIndex(source, 0, nil), let signal = WindowSignal(image)
            else { throw VoiceServiceError.incomplete }
            return signal
        }
        try Task.checkCancellation()
        if !prior.data.isEmpty && prior.data == current.data { return true }
        return try !decode(current).invalidates(decode(prior), in: region)
    }

    static func rectangle(in size: CGSize, region: SteeringRegion) -> CGRect? {
        let sx = size.width / CGFloat(WindowSignal.width)
        let sy = size.height / CGFloat(WindowSignal.height)
        let bounds = CGRect(origin: .zero, size: size)
        let area = CGRect(
            x: CGFloat(region.columns.lowerBound) * sx, y: CGFloat(region.rows.lowerBound) * sy,
            width: CGFloat(region.columns.count) * sx, height: CGFloat(region.rows.count) * sy)
        // Keep a border for overlays, labels and the position of nearby controls.
        let rect = area.insetBy(dx: -max(24, area.width / 8), dy: -max(24, area.height / 6))
            .integral.intersection(bounds)
        guard rect.width >= 128, rect.height >= 128,
            rect.width * rect.height < bounds.width * bounds.height * 0.78
        else { return nil }
        return rect
    }

    static func focus(_ picture: LocalToolPicture, region: SteeringRegion) -> Self? {
        guard let view = picture.view, view.window != nil, picture.mimeType == "image/jpeg",
            let source = CGImageSourceCreateWithData(picture.data as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
            let rect = rectangle(in: CGSize(width: image.width, height: image.height), region: region),
            let crop = image.cropping(to: rect),
            let encoded = try? WindowPictures.encode(crop, motion: true),
            encoded.jpeg.count < picture.data.count
        else { return nil }
        return Self(source: view, jpeg: encoded.jpeg, region: region, original: picture.data)
    }
}

/// A request for more context is scoped to this run of directional controls.
/// Keep only the target identity. Never retain the pixels of an older turn.
struct VoiceOverviewPreference {
    private var target: LocalToolPicture.View?

    mutating func requested(_ request: VoiceModelRequest) {
        if request.focus != nil { target = request.surface?.view }
    }

    func prefersWhole(_ picture: LocalToolPicture) -> Bool {
        guard let target, let current = picture.view, current.window != nil,
            target.app == current.app, target.window == current.window,
            picture.data.count <= 48 * 1024, picture.mimeType == "image/jpeg",
            let source = CGImageSourceCreateWithData(picture.data as CFData, nil),
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = props[kCGImagePropertyPixelWidth] as? Int,
            let height = props[kCGImagePropertyPixelHeight] as? Int
        else { return false }
        return max(width, height) <= 960
    }
}

extension VoiceModelRequest {
    /// A replacement gesture must be located afresh. Continuing the old
    /// response would retain the rejected coordinates and the original image.
    /// Keep this separate from directional observation and completion checks.
    var independentFrame: Bool { (step?.region != nil || reviewingWindow || resetVisualContext) && surface != nil }

    /// Both hints and image encoding must agree about the view being sent.
    var focus: VoiceFrame? {
        guard let preparedFocus, let surface, let step, !step.needsOverview, step.excluded.isEmpty,
            let region = step.region, preparedFocus.matches(surface, in: region)
        else { return nil }
        return preparedFocus
    }

    /// Always derive the crop from this turn's receipt. Never copy a crop to
    /// the next decision, even when the image appears unchanged.
    mutating func prepareFrame(overview: VoiceOverviewPreference? = nil) async throws {
        preparedFocus = nil
        guard let step, let region = step.region, step.excluded.isEmpty,
            !step.needsOverview, let picture = surface, overview?.prefersWhole(picture) != true
        else { return }
        let prepared = await Self.prepareFocus(picture, region)
        try Task.checkCancellation()
        preparedFocus = prepared
    }

    @concurrent
    private static func prepareFocus(_ picture: LocalToolPicture, _ region: SteeringRegion) async -> VoiceFrame? {
        VoiceFrame.focus(picture, region: region)
    }

    func payload(from start: Int, direct: Bool) throws -> [Any] {
        guard direct, independentFrame, let last = input.indices.last, start <= last,
            case .result(let id, let note, let pictures) = input[last]
        else { return try input.dropFirst(start).map { try $0.payload(direct: direct) } }

        // A full inspection may have retired an earlier run. Select context by
        // origin. Never infer roles from words, even if the entire instruction is "L".
        let context = try input[start..<last].compactMap { item -> Any? in
            switch item {
            case .words, .directive("ask", _), .directive("session_plan", _):
                return try item.payload(direct: true)
            case .screen, .output, .result, .directive:
                return nil
            }
        }
        let images = focus.map { [LocalToolPicture(data: $0.jpeg, mimeType: "image/jpeg")] } ?? pictures
        let receipt = VoiceItem.result(call: id, text: note, pictures: images)
        return try context + [receipt.payload(direct: true)]
    }
}
