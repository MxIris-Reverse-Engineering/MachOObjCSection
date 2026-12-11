import Testing
import Foundation
import MachOKit
import ObjCDump
@testable import ObjCIndexing

/// A Swift class whose layout the runtime settles: `Date` is a type of a
/// module built for library evolution, so the compiler does not know its
/// size, and the Swift runtime fills the ivar offsets in — rewriting the
/// class's `class_ro_t` — when it first initializes the class.
///
/// Touched by nothing but `RuntimeLaidOutClassTests`, which reads it before
/// and after that happens. Referring to the type (`RuntimeLaidOutFixture.self`)
/// initializes it.
@objc(ObjCIndexingRuntimeLaidOutFixture)
final class RuntimeLaidOutFixture: NSObject {
    var timestamp = Date()

    @objc var count = 0
}

/// The same kind of class as `RuntimeLaidOutFixture`, as the superclass of
/// `RuntimeLaidOutSessionSubclassFixture`: a session keeps a class's
/// superclasses, not the class itself.
///
/// Touched by nothing but
/// `RuntimeLaidOutClassTests.sessionKeepsTheSuperclassAsItFirstReadIt`.
@objc(ObjCIndexingRuntimeLaidOutSessionSuperclassFixture)
class RuntimeLaidOutSessionSuperclassFixture: NSObject {
    var timestamp = Date()

    @objc var count = 0
}

@objc(ObjCIndexingRuntimeLaidOutSessionSubclassFixture)
final class RuntimeLaidOutSessionSubclassFixture: RuntimeLaidOutSessionSuperclassFixture {
    @objc var isMarked = false
}

/// In image mode the indexer parses a class as it is when it is asked for,
/// not as it was when `prepare()` walked the image: a class the Swift runtime
/// initialized in between reads with the ivars the runtime laid out, while a
/// session keeps the superclasses as it first read them.
@Suite("A class the runtime lays out")
struct RuntimeLaidOutClassTests {
    static let className = "ObjCIndexingRuntimeLaidOutFixture"

    static let sessionSuperclassName = "ObjCIndexingRuntimeLaidOutSessionSuperclassFixture"

    static let sessionSubclassName = "ObjCIndexingRuntimeLaidOutSessionSubclassFixture"

    @Test("A class read again after the runtime initialized it has the ivars the runtime laid out")
    func readsTheRuntimeLayout() async throws {
        let indexer = try await Self.makeIndexerOfThisBundle()

        let ivarsBefore = try #require(indexer.classInfoChain(forName: Self.className)?.first).ivars
        try #require(ivarsBefore.map(\.name) == ["timestamp", "count"])

        let fixture = RuntimeLaidOutFixture()
        fixture.count = 1

        // Before, the image holds no offset; after, the one the runtime laid
        // out. (Read after the rewrite, the ivar of the `Date` is left out:
        // the parsing drops an ivar whose type or offset it cannot read, and
        // that is not what this test is about.)
        let ivarsAfter = try #require(indexer.classInfoChain(forName: Self.className)?.first).ivars
        let runtimeOffsetsByName = Dictionary(uniqueKeysWithValues: Self.runtimeIvars(of: RuntimeLaidOutFixture.self).map { ($0.name, $0.offset) })
        let countBefore = try #require(ivarsBefore.first { $0.name == "count" })
        let countAfter = try #require(ivarsAfter.first { $0.name == "count" })
        let runtimeCountOffset = try #require(runtimeOffsetsByName["count"])
        #expect(runtimeCountOffset > 0)
        #expect(Int(countBefore.offset) != runtimeCountOffset)
        #expect(Int(countAfter.offset) == runtimeCountOffset)
        for ivar in ivarsAfter {
            #expect(runtimeOffsetsByName[ivar.name] == Int(ivar.offset), "\(ivar.name)")
        }
    }

    /// Why a reading kept in a session is no reference for a reading made
    /// later: a session hands back a superclass as it read it the first
    /// time, and the runtime can lay the superclass out in between. Tests
    /// that compare a session's readings with readings made without one
    /// therefore read files, or only classes the runtime never lays out (see
    /// `ObjCOnDemandResolutionTests`).
    @Test("A session keeps a superclass as it first read it, before the runtime laid it out")
    func sessionKeepsTheSuperclassAsItFirstReadIt() async throws {
        let indexer = try await Self.makeIndexerOfThisBundle()
        let session = ObjCResolutionSession()

        let chainBefore = try #require(indexer.classInfoChain(forName: Self.sessionSubclassName, in: session))
        try #require(Array(chainBefore.map(\.name).prefix(2)) == [Self.sessionSubclassName, Self.sessionSuperclassName])

        let fixture = RuntimeLaidOutSessionSubclassFixture()
        fixture.isMarked = true

        let chainFromSession = try #require(indexer.classInfoChain(forName: Self.sessionSubclassName, in: session))
        let chainNow = try #require(indexer.classInfoChain(forName: Self.sessionSubclassName))
        try #require(chainFromSession.count > 1 && chainNow.count > 1)
        // The session hands the superclass back as it first read it; read
        // afresh, the superclass has the layout the runtime settled since.
        #expect(chainFromSession[1] == chainBefore[1])
        #expect(chainNow[1] != chainBefore[1])
        #expect(chainFromSession != chainNow)
    }

    /// An indexer over this test bundle, prepared. The bundle is located
    /// through another class of it: referring to a fixture would initialize
    /// it.
    private static func makeIndexerOfThisBundle() async throws -> ObjCInterfaceIndexer<MachOImage> {
        let imagePath = try #require(class_getImageName(ObjCIndexingFixtureHost.self).map { String(cString: $0) })
        let imageIndex = (0 ..< _dyld_image_count()).first { index in
            _dyld_get_image_name(index).map { String(cString: $0) } == imagePath
        }
        let header = try #require(imageIndex.flatMap { _dyld_get_image_header($0) })
        let indexer = ObjCInterfaceIndexer(machO: MachOImage(ptr: header), imagePath: imagePath)
        try await indexer.prepare()
        return indexer
    }

    private struct IvarLayout: Equatable {
        let name: String

        let offset: Int
    }

    private static func runtimeIvars(of objcClass: AnyClass) -> [IvarLayout] {
        var count: UInt32 = 0
        guard let ivars = class_copyIvarList(objcClass, &count) else { return [] }
        defer { free(ivars) }
        return (0 ..< Int(count)).compactMap { index in
            guard let name = ivar_getName(ivars[index]) else { return nil }
            return IvarLayout(name: String(cString: name), offset: ivar_getOffset(ivars[index]))
        }
    }
}
