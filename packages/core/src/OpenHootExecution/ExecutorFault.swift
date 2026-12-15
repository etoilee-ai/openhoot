import Foundation
import OpenHootDomain
import OpenHootPorts

import struct OpenHootContracts.CoreProblem
import protocol OpenHootContracts.CoreProblemCarrying

/// An executor failed before it was given the task, so the other one can run it without repeating work.
package struct ExecutorUnavailable: Error {
    package let reason: String
    /// Why it could not take the task, for statistics.
    package let failure: TaskFailure
    package var processExit: ProcessExit?
    /// `reason` with its code, when the core wrote it.
    package var explanation: CoreProblem?
}

/// A failed run and its cause. The description is the wording people already read; statistics use
/// `failure`, so executor output and paths in the message never become a code.
struct ExecutorFault: Error, LocalizedError, CoreProblemCarrying {
    let failure: TaskFailure
    let message: String
    var processExit: ProcessExit?
    var problem: CoreProblem?
    var errorDescription: String? { message }
}
