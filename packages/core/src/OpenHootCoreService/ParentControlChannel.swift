import Foundation
import OpenHootConnectorContracts
import OpenHootContracts
import OpenHootSupport

@MainActor
final class ParentControlChannel {
    private let input: FileHandle
    private var buffer = Data()
    private let onDisconnect: @MainActor () -> Void
    private var closed = false
    private static let maxFrameBytes = 2_097_152
    private(set) var connectorBindings: ConnectorBindings?
    var onConnectorChange: (@MainActor (ConnectorBindings?) -> Void)?
    let localToken: String
    /// Called only for a child launched with OPENHOOT_PARENT_PIPE=1. The parent writes before connecting.
    init(
        input: FileHandle = .standardInput,
        onDisconnect: @escaping @MainActor () -> Void
    ) throws {
        self.input = input
        self.onDisconnect = onDisconnect
        var bootstrap = Data()
        let end: Data.Index
        while true {
            let chunk = input.availableData
            guard !chunk.isEmpty else { throw CoreFailure("Missing parent authorization pipe") }
            let start = bootstrap.endIndex
            bootstrap.append(chunk)
            if let newline = bootstrap[start...].firstIndex(of: 10), newline <= Self.maxFrameBytes {
                end = newline
                break
            }
            guard bootstrap.count <= Self.maxFrameBytes else {
                throw CoreFailure("Parent authorization frame is too large")
            }
        }
        let frame = try JSONDecoder().decode(ParentControlFrame.self, from: bootstrap[..<end])
        guard frame.kind == "bootstrap", let token = frame.localToken, token.count >= 32,
            token.count <= 128
        else { throw CoreFailure("Invalid parent authorization") }
        localToken = token
        applyAuthorization(frame)
        buffer = Data(bootstrap.dropFirst(end + 1))
        if !buffer.isEmpty { Task { @MainActor [weak self] in self?.readFrames() } }
        input.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            Task { @MainActor in self?.receive(data) }
        }
    }
    private func receive(_ data: Data) {
        guard !closed else { return }
        guard !data.isEmpty else {
            disconnect()
            return
        }
        buffer.append(data)
        readFrames()
    }

    private func readFrames() {
        while let end = buffer.firstIndex(of: 10) {
            guard buffer.distance(from: buffer.startIndex, to: end) <= Self.maxFrameBytes else {
                disconnect()
                return
            }
            let line = buffer[..<end]
            buffer.removeSubrange(...end)
            guard let frame = try? JSONDecoder().decode(ParentControlFrame.self, from: line),
                frame.kind == "bindings"
            else {
                applyAuthorization(nil)
                continue
            }
            applyAuthorization(frame)
        }
        if buffer.count > Self.maxFrameBytes { disconnect() }
    }

    private func applyAuthorization(_ frame: ParentControlFrame?) {
        connectorBindings = frame?.connectors
        onConnectorChange?(connectorBindings)
    }

    private func disconnect() {
        close()
        onDisconnect()
    }
    func close() {
        guard !closed else { return }
        closed = true
        input.readabilityHandler = nil
        buffer.removeAll()
        applyAuthorization(nil)
    }
}
