import OpenHootContracts

/// Notices for tests that only check the sentence a capture problem carries.
extension CoreProblem {
    static func fixture(_ text: String) -> CoreProblem { CoreProblem("test.fixture", text: text) }
}
