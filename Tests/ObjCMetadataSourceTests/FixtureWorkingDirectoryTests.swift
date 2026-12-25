import Dispatch
import Foundation
import Testing

/// The fixtures' directories are made by suites that run in parallel, and each
/// is remembered for removal. Remembering them without a lock crashed the
/// whole test process now and then.
@Suite struct FixtureWorkingDirectoryTests {
    @Test func directoriesMadeAtTheSameTimeAreAllRemembered() {
        let name = "MadeAtTheSameTime"
        let count = 256
        DispatchQueue.concurrentPerform(iterations: count) { _ in
            _ = try? SuppliedClassFixture.makeWorkingDirectory(named: name)
        }
        let remembered = SuppliedClassFixture.workingDirectories
            .filter { $0.lastPathComponent.hasPrefix(name) }
        #expect(Set(remembered).count == count)
    }
}
