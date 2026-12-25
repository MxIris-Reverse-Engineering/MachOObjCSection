import Dispatch
import Foundation
import Testing

/// The fixtures' directories are made by suites that run in parallel, and each
/// is remembered for removal. Remembering them without a lock crashed the
/// whole test process now and then.
@Suite struct FixtureWorkingDirectoryTests {
    /// Nothing but the remembering is done at the same time: whatever else a
    /// thread does in between keeps the threads apart. And it is done often,
    /// so that on a busy machine one thread is seldom through with it before
    /// the others start: with every core taken, one run in 120 passed without
    /// the lock.
    @Test func directoriesRememberedAtTheSameTimeAreAllKept() {
        let directories = (0 ..< 1_000).map { URL(fileURLWithPath: "/directory-\($0)", isDirectory: true) }
        let remembered = RememberedDirectories()
        let count = 100_000
        DispatchQueue.concurrentPerform(iterations: count) { index in
            remembered.remember(directories[index % directories.count])
        }
        #expect(remembered.all.count == count)
    }
}
