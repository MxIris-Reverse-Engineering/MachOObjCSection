import Testing
import Foundation
import MachOKit
import ObjCDump
@testable import ObjCIndexing
import ObjCInterface
import ObjCMetadataSource
import ObjCTypeDecodeKit
import Semantic

/// Where the field names of a listed C struct or union come from when its own
/// encodings name none: the definitions nested in the image's own instance
/// variables first, then the ``ObjCFieldNameIndex`` a builder is given.
///
/// Every image is read from the running system's dyld shared cache on disk,
/// so a declaration prints the same however often it is printed.
@Suite(
    "Struct and union field names borrowed when printing",
    .enabled(if: FullDyldCache.host != nil, "needs the running system's dyld cache")
)
struct FieldNameIndexRenderingTests {
    // MARK: - Fixtures

    /// Images of the host cache, prepared once each, and the harvest of the
    /// whole cache, made once.
    actor HostCacheFixture {
        static let shared = HostCacheFixture()

        enum FixtureError: Swift.Error {
            case hostCacheUnavailable
            case imageNotInHostCache(String)
        }

        private var cache: FullDyldCache?

        private var preparedIndexers: [String: ObjCInterfaceIndexer<MachOFile>] = [:]

        private var wholeCacheFieldNameIndex: ObjCFieldNameIndex?

        private func hostCache() throws -> FullDyldCache {
            if let cache { return cache }
            guard let hostCache = FullDyldCache.host else { throw FixtureError.hostCacheUnavailable }
            cache = hostCache
            return hostCache
        }

        /// The image of the framework named `frameworkName`, read from the
        /// host cache.
        func image(named frameworkName: String) throws -> MachOFile {
            let suffix = "/\(frameworkName).framework/Versions/A/\(frameworkName)"
            let alternativeSuffix = "/\(frameworkName).framework/Versions/C/\(frameworkName)"
            guard let image = try hostCache().machOFiles().first(where: {
                $0.imagePath.hasSuffix(suffix) || $0.imagePath.hasSuffix(alternativeSuffix)
            }) else {
                throw FixtureError.imageNotInHostCache(frameworkName)
            }
            return image
        }

        func indexer(forFrameworkNamed frameworkName: String) async throws -> (indexer: ObjCInterfaceIndexer<MachOFile>, machO: MachOFile) {
            let machO = try image(named: frameworkName)
            if let indexer = preparedIndexers[frameworkName] {
                return (indexer, machO)
            }
            let indexer = ObjCInterfaceIndexer(machO: machO, imagePath: machO.imagePath)
            try await indexer.prepare()
            preparedIndexers[frameworkName] = indexer
            return (indexer, machO)
        }

        /// The instance variables of every image of the host cache.
        func wholeCacheHarvest() throws -> ObjCFieldNameIndex {
            if let wholeCacheFieldNameIndex { return wholeCacheFieldNameIndex }
            let index = ObjCFieldNameIndex(harvestingInstanceVariablesOf: try hostCache().machOFiles())
            wholeCacheFieldNameIndex = index
            return index
        }
    }

    // MARK: - Helpers

    /// An index holding exactly the definitions `encodings` name, as if they
    /// were instance variables of some other image.
    private static func suppliedIndex(harvesting encodings: [String]) -> ObjCFieldNameIndex {
        var index = ObjCFieldNameIndex()
        for encoding in encodings {
            index.harvestInstanceVariable(encoding: encoding)
        }
        return index
    }

    /// The tags of the structs (`s`) or unions (`u`) that are the top-level
    /// type of an instance variable of some class `indexer` lists. Each class
    /// is read on its own, without its superclasses.
    private static func topLevelInstanceVariableTags(in indexer: ObjCInterfaceIndexer<MachOFile>, machO: MachOFile) -> Set<String> {
        var tags: Set<String> = []
        for className in indexer.classNames {
            guard let objcClass = indexer.classRecord(forName: className)?.objcClass else { continue }
            for instanceVariable in machO.objcClassInfo(of: objcClass)?.ivars ?? [] {
                switch instanceVariable.type {
                case .struct(let tag?, _):
                    tags.insert("s \(tag)")
                case .union(let tag?, _):
                    tags.insert("u \(tag)")
                default:
                    break
                }
            }
        }
        return tags
    }

    // MARK: - The Image's Own Instance Variables

    @Test("A struct the image only nests in instance variables takes their names")
    func structDefinitionTakesNamesFromItsOwnNestedInstanceVariable() async throws {
        let (indexer, machO) = try await HostCacheFixture.shared.indexer(forFrameworkNamed: "QuartzCore")
        let topLevelTags = Self.topLevelInstanceVariableTags(in: indexer, machO: machO)
        #expect(!topLevelTags.contains("s CGPoint"), "QuartzCore lists CGPoint only from encodings that name no field")
        #expect(!topLevelTags.contains("s CAPoint3D"))

        let builder = ObjCInterfaceBuilder(indexer: indexer, machO: machO)

        let point = try #require(builder.structInterface(named: "CGPoint")?.string)
        #expect(point.contains("double x;"))
        #expect(point.contains("double y;"))
        #expect(!point.contains("x0;"))

        let point3D = try #require(builder.structInterface(named: "CAPoint3D")?.string)
        #expect(point3D.contains("double x;"))
        #expect(point3D.contains("double y;"))
        #expect(point3D.contains("double z;"))
    }

    // MARK: - A Supplied Index

    @Test("A struct with unnamed fields takes the names of the index the builder is given")
    func structDefinitionTakesNamesFromSuppliedIndex() async throws {
        let (indexer, machO) = try await HostCacheFixture.shared.indexer(forFrameworkNamed: "Foundation")

        let plain = try #require(ObjCInterfaceBuilder(indexer: indexer, machO: machO).structInterface(named: "CGPoint")?.string)
        #expect(plain.contains("double x0;"), "Foundation itself names no field of CGPoint")
        #expect(plain.contains("double x1;"))

        let supplied = Self.suppliedIndex(harvesting: [#"{CGPoint="x"d"y"d}"#])
        let borrowed = try #require(ObjCInterfaceBuilder(indexer: indexer, machO: machO, fieldNameIndex: supplied).structInterface(named: "CGPoint")?.string)
        #expect(borrowed.contains("double x;"))
        #expect(borrowed.contains("double y;"))
        #expect(!borrowed.contains("x0;"))

        let otherLayout = Self.suppliedIndex(harvesting: [#"{CGPoint="x"f"y"f}"#])
        let notBorrowed = try #require(ObjCInterfaceBuilder(indexer: indexer, machO: machO, fieldNameIndex: otherLayout).structInterface(named: "CGPoint")?.string)
        #expect(notBorrowed == plain, "names of another layout are not taken")
    }

    @Test("A struct whose tag and layout are seen with two sets of names keeps its unnamed fields")
    func structDefinitionIgnoresAmbiguousSuppliedNames() async throws {
        let (indexer, machO) = try await HostCacheFixture.shared.indexer(forFrameworkNamed: "Foundation")
        let plain = try #require(ObjCInterfaceBuilder(indexer: indexer, machO: machO).structInterface(named: "CGPoint")?.string)

        let ambiguous = Self.suppliedIndex(harvesting: [#"{CGPoint="x"d"y"d}"#, #"{CGPoint="horizontal"d"vertical"d}"#])
        let printed = try #require(ObjCInterfaceBuilder(indexer: indexer, machO: machO, fieldNameIndex: ambiguous).structInterface(named: "CGPoint")?.string)
        #expect(printed == plain, "two sets of names for one layout name nothing")
        #expect(printed.contains("double x0;"))
    }

    @Test("Foundation's CGPoint prints its names once the whole host cache is harvested")
    func foundationStructTakesNamesFromHostCacheHarvest() async throws {
        let (indexer, machO) = try await HostCacheFixture.shared.indexer(forFrameworkNamed: "Foundation")
        let wholeCache = try await HostCacheFixture.shared.wholeCacheHarvest()

        let structNamesBefore = Set(indexer.structNames)
        let plain = try #require(ObjCInterfaceBuilder(indexer: indexer, machO: machO).structInterface(named: "CGPoint")?.string)
        #expect(plain.contains("double x0;"))

        let builder = ObjCInterfaceBuilder(indexer: indexer, machO: machO, fieldNameIndex: wholeCache)
        let point = try #require(builder.structInterface(named: "CGPoint")?.string)
        #expect(point.contains("double x;"))
        #expect(point.contains("double y;"))
        let rectangle = try #require(builder.structInterface(named: "CGRect")?.string)
        #expect(rectangle.contains("struct CGPoint origin;"))
        #expect(rectangle.contains("struct CGSize size;"))

        #expect(Set(indexer.structNames) == structNamesBefore)
    }

    @Test("The image's own names win over the supplied ones")
    func ownNamesWinOverSuppliedNames() async throws {
        let (indexer, machO) = try await HostCacheFixture.shared.indexer(forFrameworkNamed: "QuartzCore")
        let supplied = Self.suppliedIndex(harvesting: [
            #"{CGPoint="horizontal"d"vertical"d}"#,
            #"{CAPoint3D="first"d"second"d"third"d}"#,
        ])
        let builder = ObjCInterfaceBuilder(indexer: indexer, machO: machO, fieldNameIndex: supplied)

        let point = try #require(builder.structInterface(named: "CGPoint")?.string)
        #expect(point.contains("double x;"))
        #expect(!point.contains("horizontal"))

        let point3D = try #require(builder.structInterface(named: "CAPoint3D")?.string)
        #expect(point3D.contains("double z;"))
        #expect(!point3D.contains("third"))
    }

    @Test("A definition whose fields are all named prints as it is")
    func fullyNamedDefinitionIsLeftAlone() async throws {
        let (indexer, machO) = try await HostCacheFixture.shared.indexer(forFrameworkNamed: "AppKit")
        #expect(Self.topLevelInstanceVariableTags(in: indexer, machO: machO).contains("s CGPoint"), "AppKit names CGPoint in an instance variable of its own")

        let plain = try #require(ObjCInterfaceBuilder(indexer: indexer, machO: machO).structInterface(named: "CGPoint")?.string)
        #expect(plain.contains("double x;"))

        let supplied = Self.suppliedIndex(harvesting: [#"{CGPoint="first"d"second"d}"#])
        let rendered = try #require(ObjCInterfaceBuilder(indexer: indexer, machO: machO, fieldNameIndex: supplied).structInterface(named: "CGPoint")?.string)
        #expect(rendered == plain)
    }

    @Test("A union with unnamed fields takes the names of the index the builder is given")
    func unionDefinitionTakesNamesFromSuppliedIndex() async throws {
        // SpriteKit passes GLKit's vector union to methods only; GLKit keeps
        // one in an instance variable, anonymous members and all.
        let (indexer, machO) = try await HostCacheFixture.shared.indexer(forFrameworkNamed: "SpriteKit")
        let wholeCache = try await HostCacheFixture.shared.wholeCacheHarvest()

        let plain = try #require(ObjCInterfaceBuilder(indexer: indexer, machO: machO).unionInterface(named: "_GLKVector3")?.string)
        #expect(plain.contains("float x0;"))
        #expect(plain.contains("float x3[3];"))

        let borrowed = try #require(ObjCInterfaceBuilder(indexer: indexer, machO: machO, fieldNameIndex: wholeCache).unionInterface(named: "_GLKVector3")?.string)
        #expect(borrowed.hasPrefix("union _GLKVector3 {"))
        for field in ["float x;", "float y;", "float z;", "float r;", "float s;", "float p;", "float v[3];"] {
            #expect(borrowed.contains(field), "\(field) in \(borrowed)")
        }
        #expect(!borrowed.contains("x0;"))
    }

    // MARK: - What Is Listed

    @Test("Borrowing names lists no other struct or union")
    func listedStructAndUnionNamesDoNotChange() async throws {
        let (indexer, machO) = try await HostCacheFixture.shared.indexer(forFrameworkNamed: "QuartzCore")
        let wholeCache = try await HostCacheFixture.shared.wholeCacheHarvest()
        let structNames = Set(indexer.structNames)
        let unionNames = Set(indexer.unionNames)

        // QuartzCore has a ContentStreamClientFrame only inside other structs
        // of its instance variables, never as the top-level type of an
        // encoding: the image's own harvest names it, and it stays unlisted.
        let ownHarvest = ObjCFieldNameIndex(harvestingInstanceVariablesOf: [machO])
        #expect(ownHarvest.occurrenceCountsByRecord.keys.contains { !$0.isUnion && $0.tag == "ContentStreamClientFrame" })
        #expect(!structNames.contains("ContentStreamClientFrame"))
        #expect(!indexer.containsStruct(named: "ContentStreamClientFrame"))

        let builder = ObjCInterfaceBuilder(indexer: indexer, machO: machO, fieldNameIndex: wholeCache)
        #expect(builder.structInterface(named: "ContentStreamClientFrame") == nil)
        for name in structNames {
            #expect(builder.structInterface(named: name) != nil)
        }
        for name in unionNames {
            #expect(builder.unionInterface(named: name) != nil)
        }

        #expect(Set(indexer.structNames) == structNames)
        #expect(Set(indexer.unionNames) == unionNames)
    }
}
