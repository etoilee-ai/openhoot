import CoreGraphics
import Foundation
import Observation
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation

@MainActor @Observable
final class DictionaryModel {
    struct Term: Identifiable, Equatable, Sendable {
        let id: String
        let term: String
        let source: Source
        let heat: Double
        let size: CGSize
        fileprivate(set) var point: CGPoint
    }

    /// A term just added glows while the cloud moves to it.
    enum Highlight: Equatable, Sendable { case none, landed }

    enum Motion: Equatable, Sendable { case still, drifting, moving }

    typealias Entry = ProofreadingDictionary.Entry
    typealias Source = ProofreadingDictionary.Source
    static let undoLifetime = Duration.seconds(5)
    static let landingLifetime = Duration.milliseconds(950)

    let dictionary: ProofreadingDictionary
    let usage = DictionaryUsage()
    enum Column { case heard, added }
    struct Order: Hashable {
        let column: Column
        let descending: Bool
    }
    private(set) var order = Order(column: .heard, descending: true)
    var query = ""
    private(set) var composing = false
    var draftEnabled = true
    private(set) var filter: Source?
    private(set) var editing: Entry?
    private(set) var issue: AppText?
    private(set) var removed: Entry?
    private(set) var terms: [Term] = []
    private(set) var draft = ""
    private(set) var camera = WordCloudCamera()
    private(set) var viewport = CGSize.zero
    private(set) var landed: String?
    private(set) var hovered: String?
    private(set) var dragging = false
    private(set) var time = 0.0
    private(set) var fluid: [CGVector] = []
    var reduceMotion = false
    private var target: WordCloudCamera?
    private var velocity = CGVector.zero
    private var fluidMoving = false

    @ObservationIgnored private var history: [String: CGPoint] = [:]
    @ObservationIgnored private var fluidVelocity: [CGVector] = []
    @ObservationIgnored private var anchor = CGPoint.zero
    @ObservationIgnored private var lastMove: Date?
    @ObservationIgnored private var pinchBase: Double?
    @ObservationIgnored private var fitted = false
    @ObservationIgnored private var landingTimer: Task<Void, Never>?

    init(dictionary: ProofreadingDictionary) {
        self.dictionary = dictionary
    }

    private var proposed: Entry {
        var entry = editing ?? Entry(term: draft, enabled: true)
        entry.term = draft
        entry.enabled = draftEnabled
        return entry
    }

    var canAdd: Bool {
        guard dictionary.loadError == nil, let value = try? proposed.validated() else { return false }
        let key = value.key
        return value != editing && !dictionary.entries.contains { $0.id != value.id && $0.key == key }
    }

    func reload() {
        dictionary.reload()
        guard dictionary.loadError == nil else { return }
        clear()
        removed = nil
        refresh()
    }

    func highlight(_ key: String) -> Highlight { key == landed ? .landed : .none }

    func point(of key: String) -> CGPoint? {
        terms.first { $0.id == key }?.point
    }

    func screen(_ index: Int) -> CGPoint {
        let term = terms[index]
        let base = camera.screen(term.point, in: viewport)
        let amplitude = reduceMotion ? 0 : 1.05 * min(1, camera.zoom + 0.25)
        let phase = Double(index) * 0.6180339 * 2 * .pi * 0.15
        return CGPoint(
            x: base.x + fluid[index].dx + sin(time * 0.55 + term.point.x * 0.003 + phase) * amplitude,
            y: base.y + fluid[index].dy + cos(time * 0.47 + term.point.y * 0.003 - phase) * amplitude)
    }

    func motion(drift: Bool) -> Motion {
        let paused = hovered != nil && !dragging
        if target != nil || fluidMoving || (!dragging && !paused && coasting) { return .moving }
        return drift && !terms.isEmpty && !paused && !reduceMotion ? .drifting : .still
    }

    func resize(_ size: CGSize) {
        viewport = size
        fitIfNeeded()
    }

    func sort(by next: Column) {
        landingTimer?.cancel()
        landed = nil
        order = Order(column: next, descending: order.column != next || !order.descending)
    }

    func rows(counts: [UUID: Int]) -> [Entry] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return dictionary.entries.filter { entry in
            (filter == nil || entry.source == filter)
                && (text.isEmpty || entry.term.localizedStandardContains(text)
                    || entry.alias.localizedStandardContains(text))
        }.sorted { lhs, rhs in
            if order.column == .heard {
                let a = counts[lhs.id, default: 0]
                let b = counts[rhs.id, default: 0]
                if a != b { return order.descending ? a > b : a < b }
            }
            // Break usage ties by recency. Undated entries keep their relative file order.
            guard let a = lhs.addedAt, let b = rhs.addedAt else { return lhs.addedAt != nil }
            return order.column == .heard || order.descending ? a > b : a < b
        }
    }

    func add() {
        clear()
        composing = true
    }

    func type(_ text: String) {
        draft = text
        issue = nil
    }

    func clear() {
        editing = nil
        composing = false
        draftEnabled = true
        type("")
    }

    func edit(_ key: String) {
        guard dictionary.loadError == nil,
            let entry = dictionary.entries.first(where: { $0.id.uuidString == key })
        else { return }
        editing = entry
        composing = true
        draftEnabled = entry.enabled
        type(entry.term)
    }

    func selectSource(_ source: Source?) {
        guard filter != source else { return }
        filter = source
        if let editing, let source, editing.source != source { clear() }
        stopCamera()
        fitted = false
        refresh()
        fitIfNeeded()
    }

    private func reveal(_ entry: Entry) {
        query = ""
        if let filter, filter != entry.source {
            selectSource(nil)
        } else {
            refresh()
        }
        land(entry.id.uuidString)
    }

    /// Return on an existing spelling takes the user to that term without changing its settings.
    func submit() {
        guard dictionary.loadError == nil, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        do {
            let entry = try proposed.validated()
            let key = entry.key
            if editing == nil, let found = dictionary.entries.first(where: { $0.key == key }) {
                clear()
                return reveal(found)
            }
            try dictionary.save(entry)
            if removed?.key == key { removed = nil }
            clear()
            reveal(entry)
        } catch { issue = AppText(error: error) }
    }

    func remove(_ key: String) {
        guard let entry = dictionary.entries.first(where: { $0.id.uuidString == key }) else { return }
        do {
            try dictionary.remove(entry.id)
            if editing?.id == entry.id { clear() }
            removed = entry
            issue = nil
            refresh()
        } catch { issue = AppText(error: error) }
    }

    func dismissUndo() { removed = nil }

    func undo() {
        guard let removed else { return }
        do {
            try dictionary.save(removed)
            self.removed = nil
            issue = nil
            reveal(removed)
        } catch { issue = AppText(error: error) }
    }

    func zoomIn() { move(to: camera.scaled(by: WordCloudCamera.buttonStep)) }

    func zoomOut() { move(to: camera.scaled(by: 1 / WordCloudCamera.buttonStep)) }

    func resetCamera() { move(to: WordCloudCamera(zoom: fitZoom)) }

    func wheel(deltaY: Double, pinch: Bool, at pointer: CGPoint) {
        stopCamera()
        camera.wheel(deltaY: deltaY, pinch: pinch, at: pointer, in: viewport)
    }

    func magnify(_ magnification: Double, at start: CGPoint) {
        stopCamera()
        let base = pinchBase ?? camera.zoom
        pinchBase = base
        camera.zoom(to: base * magnification, at: start, in: viewport)
    }

    func endMagnify() { pinchBase = nil }

    func drag(by delta: CGVector, at location: CGPoint, time now: Date) {
        if !dragging {
            dragging = true
            hovered = nil
            stopCamera()
        }
        camera.pan(by: delta)
        velocity = CGVector(dx: velocity.dx * 0.35 + delta.dx * 0.65, dy: velocity.dy * 0.35 + delta.dy * 0.65)
        anchor = location
        lastMove = now
        impulse(delta, at: location)
    }

    func endDrag(time now: Date) {
        if reduceMotion || now.timeIntervalSince(lastMove ?? now) > 0.06 { velocity = .zero }
        dragging = false
    }

    func hover(_ key: String, _ inside: Bool) {
        guard !dragging else { return }
        if inside {
            hovered = key
            velocity = .zero
            fluidVelocity = fluidVelocity.map { _ in .zero }
        } else if hovered == key {
            hovered = nil
        }
    }

    func tick(_ seconds: Double, drift: Bool) {
        let frames = min(4, max(0, seconds * 60))
        let paused = hovered != nil && !dragging
        if drift && !paused && !reduceMotion { time += min(0.05, seconds) }
        if let target {
            ease(toward: target, frames: frames)
        } else if !dragging && !paused && coasting {
            let step = CGVector(dx: velocity.dx * frames, dy: velocity.dy * frames)
            camera.pan(by: step)
            impulse(step, at: anchor)
            let decay = pow(0.91, frames)
            velocity = CGVector(dx: velocity.dx * decay, dy: velocity.dy * decay)
        }
        if reduceMotion {
            stillFluid()
        } else if !paused {
            stepFluid(frames: max(1, Int(frames.rounded())))
        }
    }

    private var coasting: Bool { abs(velocity.dx) > 0.08 || abs(velocity.dy) > 0.08 }

    private var fitZoom: Double {
        WordCloudCamera.fit(terms.map { ($0.point, $0.size) }, in: viewport)
    }

    private func land(_ key: String) {
        if let point = point(of: key) { move(to: .centering(point, zoom: max(1, camera.zoom))) }
        landed = key
        landingTimer?.cancel()
        landingTimer = Task { [weak self] in
            do { try await Task.sleep(for: Self.landingLifetime) } catch { return }
            guard let self, self.landed == key else { return }
            self.landed = nil
        }
    }

    private func move(to destination: WordCloudCamera) {
        velocity = .zero
        if reduceMotion {
            camera = destination
            target = nil
        } else {
            target = destination
        }
    }

    private func stopCamera() {
        target = nil
        velocity = .zero
    }

    private func ease(toward destination: WordCloudCamera, frames: Double) {
        guard !reduceMotion else {
            camera = destination
            target = nil
            return
        }
        let previous = camera
        let share = 1 - pow(0.8, frames)
        camera = WordCloudCamera(
            panX: camera.panX + (destination.panX - camera.panX) * share,
            panY: camera.panY + (destination.panY - camera.panY) * share,
            zoom: camera.zoom + (destination.zoom - camera.zoom) * share)
        impulse(
            CGVector(dx: camera.panX - previous.panX, dy: camera.panY - previous.panY),
            at: CGPoint(x: viewport.width * 0.5, y: viewport.height * 0.5))
        if abs(destination.panX - camera.panX) < 0.2 && abs(destination.panY - camera.panY) < 0.2
            && abs(destination.zoom - camera.zoom) < 0.0015
        {
            camera = destination
            target = nil
        }
    }

    private func impulse(_ delta: CGVector, at anchor: CGPoint) {
        guard !reduceMotion, !terms.isEmpty else { return }
        let radiusSquared = 280.0 * 280.0
        for index in terms.indices {
            let point = camera.screen(terms[index].point, in: viewport)
            let distanceSquared = pow(point.x - anchor.x, 2) + pow(point.y - anchor.y, 2)
            let strength = 0.085 * (1 - exp(-distanceSquared / radiusSquared)) * (0.75 + (1 - terms[index].heat) * 0.45)
            fluidVelocity[index].dx -= delta.dx * strength
            fluidVelocity[index].dy -= delta.dy * strength
        }
        fluidMoving = true
    }

    private func stepFluid(frames: Int) {
        guard fluidMoving else { return }
        var offsets = fluid
        var moving = false
        for _ in 0..<min(frames, 4) {
            moving = false
            for index in offsets.indices {
                var velocity = fluidVelocity[index]
                var offset = offsets[index]
                velocity.dx = (velocity.dx - offset.dx * 0.17) * 0.56
                velocity.dy = (velocity.dy - offset.dy * 0.17) * 0.56
                offset.dx = max(-10, min(10, offset.dx + velocity.dx))
                offset.dy = max(-10, min(10, offset.dy + velocity.dy))
                if abs(offset.dx) > 0.03 || abs(offset.dy) > 0.03 || abs(velocity.dx) > 0.02 || abs(velocity.dy) > 0.02
                {
                    moving = true
                } else {
                    offset = .zero
                    velocity = .zero
                }
                offsets[index] = offset
                fluidVelocity[index] = velocity
            }
        }
        fluid = offsets
        fluidMoving = moving
    }

    private func stillFluid() {
        guard fluidMoving || fluid.contains(where: { $0 != .zero }) else { return }
        fluid = fluid.map { _ in .zero }
        fluidVelocity = fluidVelocity.map { _ in .zero }
        fluidMoving = false
    }

    private func fitIfNeeded() {
        guard !fitted, viewport != .zero, !terms.isEmpty else { return }
        camera = WordCloudCamera(zoom: fitZoom)
        target = nil
        fitted = true
    }

    func refresh() {
        guard viewport != .zero else { return }
        let entries = dictionary.entries.filter { filter == nil || $0.source == filter }
        guard
            entries.count != terms.count
                || !zip(entries, terms).allSatisfy({
                    $0.id.uuidString == $1.id && $0.term == $1.term && $0.source == $1.source
                })
        else { return }
        // The local dictionary is newest first. Size reflects this order without collecting usage.
        let sized = entries.enumerated().map { rank, entry in
            let heat = 0.22 + 0.78 * pow(0.90, Double(rank))
            return Term(
                id: entry.id.uuidString, term: entry.term, source: entry.source, heat: heat,
                size: WordCloudPillStyle.size(entry.term, heat, automatic: entry.source == .automatic), point: .zero)
        }
        let placed = WordCloudLayout.place(
            sized.map { WordCloudLayout.Item(id: $0.id, heat: $0.heat, size: $0.size) }, from: history)
        history = placed
        let carried = Dictionary(
            terms.indices.map { (terms[$0].id, (fluid[$0], fluidVelocity[$0])) },
            uniquingKeysWith: { first, _ in first })
        terms = sized.map { term in
            var term = term
            term.point = placed[term.id] ?? .zero
            return term
        }
        fluid = terms.map { carried[$0.id]?.0 ?? .zero }
        fluidVelocity = terms.map { carried[$0.id]?.1 ?? .zero }
        if hovered.map({ key in !terms.contains { $0.id == key } }) == true { hovered = nil }
        fitIfNeeded()
        if terms.isEmpty {
            fitted = false
            stopCamera()
            camera = WordCloudCamera()
        }
    }
}
