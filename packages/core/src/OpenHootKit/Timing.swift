import Foundation

func timed<Value>(_ operation: () throws -> Value) rethrows -> (Value, Double) {
    let clock = ContinuousClock()
    let start = clock.now
    let value = try operation()
    return (value, (clock.now - start) / .milliseconds(1))
}
