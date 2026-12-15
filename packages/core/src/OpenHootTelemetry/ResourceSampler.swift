import Darwin
import Foundation

/// Current resident memory and CPU share of this process since the previous sample.
package struct ResourceSampler {
    package struct Sample: Equatable {
        package var rssMB: Double
        package var cpuPercent: Double?
    }

    private var previous: (cpu: Double, wall: Double)?

    package init() {}

    package mutating func sample() -> Sample {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let cpu =
            Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
        let wall = ProcessInfo.processInfo.systemUptime
        defer { previous = (cpu, wall) }
        let percent = previous.flatMap { last -> Double? in
            let elapsed = wall - last.wall
            return elapsed > 0 ? max(0, (cpu - last.cpu) / elapsed * 100) : nil
        }
        return Sample(rssMB: Self.residentMB(), cpuPercent: percent)
    }

    private static func residentMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(
            MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return 0 }
        return Double(info.resident_size) / 1024 / 1024
    }
}
