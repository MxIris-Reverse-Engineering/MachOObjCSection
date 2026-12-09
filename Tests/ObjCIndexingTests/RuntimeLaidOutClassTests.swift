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

/// In image mode the indexer parses a class as it is when it is asked for,
/// not as it was when `prepare()` walked the image: a class the Swift runtime
/// initialized in between reads with the ivars the runtime laid out.
@Suite("A class the runtime lays out")
struct RuntimeLaidOutClassTests {
    static let className = "ObjCIndexingRuntimeLaidOutFixture"

    @Test("A class read again after the runtime initialized it has the ivars the runtime laid out")
    func readsTheRuntimeLayout() async throws {
        // Located through another class of this bundle: referring to the
        // fixture would initialize it.
        let imagePath = try #require(class_getImageName(ObjCIndexingFixtureHost.self).map { String(cString: $0) })
        let imageIndex = (0 ..< _dyld_image_count()).first { index in
            _dyld_get_image_name(index).map { String(cString: $0) } == imagePath
        }
        let header = try #require(imageIndex.flatMap { _dyld_get_image_header($0) })
        let indexer = ObjCInterfaceIndexer(machO: MachOImage(ptr: header), imagePath: imagePath)
        try await indexer.prepare()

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
