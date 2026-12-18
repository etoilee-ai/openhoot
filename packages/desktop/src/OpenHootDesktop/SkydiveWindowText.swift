import AppKit
import Vision

/// Raw labels live for a single decision. Visual learning accepts only recognized
/// static actions and discards the rest on this Mac.
struct SkydiveWindowText: Sendable {
    struct Label: Sendable {
        let text: String
        let rect: CGRect
        var center: CGPoint { CGPoint(x: rect.midX, y: rect.midY) }
    }
    let size: CGSize
    let labels: [Label]
    var overlay: SkydiveLiveFrames.Window?

    @concurrent static func read(_ frame: SkydiveLiveFrames.Frame, hints: [String]) async throws -> Self {
        try await read(image: frame.image, size: frame.bounds.size, hints: hints, confidence: 0.45)
    }

    @concurrent static func read(image: CGImage, size: CGSize, hints: [String], confidence: Float) async throws -> Self
    {
        let sx = CGFloat(image.width) / size.width
        let sy = CGFloat(image.height) / size.height
        guard sx > 0, sy > 0, abs(sx - sy) < 0.04 else { throw SkydiveAccessibility.Problem.stale }
        try Task.checkCancellation()
        let w = image.width
        let h = image.height
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.customWords = hints
        try VNImageRequestHandler(cgImage: image).perform([request])
        try Task.checkCancellation()
        let visible = CGRect(origin: .zero, size: size)
        var labels = [Label]()
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first, candidate.confidence >= confidence else {
                continue
            }
            let box = observation.boundingBox
            let rect = CGRect(
                x: box.minX * CGFloat(w) / sx,
                y: (1 - box.maxY) * CGFloat(h) / sy,
                width: box.width * CGFloat(w) / sx, height: box.height * CGFloat(h) / sy)
            guard visible.contains(rect) else { continue }
            labels.append(Label(text: candidate.string, rect: rect))
        }
        return Self(size: size, labels: labels)
    }
}
