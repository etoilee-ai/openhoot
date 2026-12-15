import Foundation

/// Decode 16 kHz signed PCM16 little-endian. Interleaved samples retain their channel order.
enum AudioClip {
    static let sampleRate = 16_000

    static func samples(from bytes: Data) throws -> [Float] {
        guard bytes.count.isMultiple(of: 2) else {
            throw OpenHootKitError.inferenceFailed("The audio packet contains an incomplete PCM16 sample.")
        }
        return bytes.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            stride(from: 0, to: buffer.count, by: 2).map { index in
                let value = buffer.loadUnaligned(fromByteOffset: index, as: Int16.self)
                return Float(Int16(littleEndian: value)) / 32768
            }
        }
    }
}
