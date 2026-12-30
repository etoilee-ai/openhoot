import Accelerate
import XCTest

@testable import OpenHootKit

final class MeetingEchoCancellerTests: XCTestCase {
    private func playback(_ count: Int) -> [Float] {
        var seed: UInt32 = 729
        var sample: Float = 0
        return (0..<count).map { i in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            sample = 0.75 * sample + Float(Int32(bitPattern: seed)) / Float(Int32.max) * 0.16
            return sample * (0.7 + 0.3 * cos(Float(i) / 830))
        }
    }

    func testQuietInterruptionSurvivesStrongerReflections() throws {
        let system = playback(48_000)
        let reply = 20_697..<30_815
        var mic = [Float](repeating: 0, count: system.count)
        var local = mic
        for i in 3_817..<mic.count {
            mic[i] = system[i - 1_463] * 0.4 - system[i - 1_891] * 0.24 + system[i - 3_817] * 0.11
            if reply.contains(i) {
                local[i] = 0.009 * sin(Float(i) * 0.21) + 0.006 * cos(Float(i) * 0.35)
                mic[i] += local[i]
            }
        }
        var filter = try MeetingEchoCanceller()
        let output = filter.append(microphone: mic, system: system, finishing: true).flatMap(\.mic)
        let error = vDSP.subtract(output, local)
        XCTAssertLessThan(vDSP.meanSquare(error[reply]), vDSP.meanSquare(local[reply]) * 0.1)
        XCTAssertLessThan(vDSP.meanSquare(output[8_000..<reply.lowerBound]), 1e-6)
        XCTAssertLessThan(vDSP.meanSquare(output[reply.upperBound...]), 1e-6)
    }

    func testLoudReplyDoesNotStopSubtractionOfAnEstablishedPath() throws {
        let system = playback(32_000)
        var mic = [Float](repeating: 0, count: system.count)
        var local = mic
        let overlap = 12_800..<27_200
        for i in 1_029..<mic.count {
            if overlap.contains(i) { local[i] = 0.18 * sin(Float(i) * 0.08) }
            mic[i] = local[i] + 0.15 * system[i - 1_029]
        }
        var filter = try MeetingEchoCanceller()
        let output = filter.append(microphone: mic, system: system, finishing: true).flatMap(\.mic)
        let bleed = vDSP.subtract(mic[overlap], local[overlap])
        let error = vDSP.subtract(output[overlap], local[overlap])
        XCTAssertLessThan(vDSP.meanSquare(error), vDSP.meanSquare(bleed) * 0.2)
    }

    func testDriftingDiffuseRoomDoesNotOpenTheMicAroundAShortReply() throws {
        let system = playback(48_000)
        let delay = 1_037
        var seed: UInt32 = 612
        var room = (0..<1_500).map { i -> Float in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return 0.012 * exp(-Float(i) / 520) * Float(Int32(bitPattern: seed)) / Float(Int32.max)
        }
        room[0] += 0.11
        room[181] -= 0.055
        let reflected = vDSP.convolve([Float](repeating: 0, count: room.count) + system, withKernel: room)
        let reply = 18_385..<25_321
        var mic = [Float](repeating: 0, count: system.count)
        var local = mic
        for i in delay..<mic.count {
            let position = Float(i - delay) * 0.99994
            let index = Int(position)
            let fraction = position - Float(index)
            let echo = reflected[index] * (1 - fraction) + reflected[index + 1] * fraction
            if reply.contains(i) { local[i] = 0.075 * sin(Float(i) * 0.13) }
            mic[i] = echo * (0.8 + 0.2 * sin(Float(i) / 3_600)) + local[i]
        }
        var filter = try MeetingEchoCanceller()
        let output = filter.append(microphone: mic, system: system, finishing: true).flatMap(\.mic)
        try checkPacketization(mic, system: system, expected: output)
        for span in [0..<17_600, 25_600..<mic.count] {
            XCTAssertLessThan(vDSP.meanSquare(output[span]), vDSP.meanSquare(mic[span]) * 0.01)
        }
        let error = vDSP.subtract(output[reply], local[reply])
        XCTAssertLessThan(vDSP.meanSquare(error), vDSP.meanSquare(local[reply]) * 0.15)
    }

    func testPacketsAndStopPreserveBothClocksAndIndependentAudio() throws {
        let system = playback(32_057)
        let mic = system.indices.map { Float(0.006 * sin(0.1 * Double($0))) }
        try checkPacketization(mic, system: system, expected: mic)
    }

    private func checkPacketization(_ mic: [Float], system: [Float], expected: [Float]) throws {
        var filter = try MeetingEchoCanceller()
        var clean = [Float]()
        var playback = [Float]()
        for start in stride(from: 0, to: mic.count, by: 793) {
            let end = min(start + 793, mic.count)
            let pair = filter.append(microphone: Array(mic[start..<end]), system: Array(system[start..<end]))
            clean += pair.flatMap(\.mic)
            playback += pair.flatMap(\.system)
            XCTAssertEqual(clean.count, playback.count)
            XCTAssertLessThan(end - clean.count, 1_600)
        }
        let tail = filter.append(microphone: [], system: [], finishing: true)
        XCTAssertTrue(clean + tail.flatMap(\.mic) == expected)
        XCTAssertTrue(playback + tail.flatMap(\.system) == system)
        XCTAssertTrue(filter.append(microphone: [], system: [], finishing: true).isEmpty)
    }
}
