import Dispatch
import Foundation
import Testing

/// The fixtures' directories are made by suites that run in parallel, and each
/// is remembered for removal. Remembering them without a lock crashed the
/// whole test process now and then.
@Suite struct FixtureWorkingDirectoryTests {
    /// Nothing but the remembering is done at the same time, and often:
    /// whatever else a thread does in between keeps the threads apart.
    @Test func directoriesRememberedAtTheSameTimeAreAllKept() {
        let directories = (0 ..< 10_000).map { URL(fileURLWithPath: "/directory-\($0)", isDirectory: true) }
        let remembered = RememberedDirectories()
        DispatchQueue.concurrentPerform(iterations: directories.count) { index in
            remembered.remember(directories[index])
        }
        #expect(remembered.all.count == directories.count)
    }
}
