import Testing
import Foundation
import MachOKit
import MachOObjCSection
import ObjCMetadataSource
@testable import ObjCIndexing
internal import MachOKitExtensions

// MARK: - Fixtures

@objc(ObjCRelationshipFixtureBaseProtocol)
protocol ObjCRelationshipFixtureBaseProtocol {}

@objc(ObjCRelationshipFixtureProtocol)
protocol ObjCRelationshipFixtureProtocol: ObjCRelationshipFixtureBaseProtocol {
    func objcRelationshipFixtureMethod()
}

/// Its superclass is another image's, and three levels from the root.
@objc(ObjCRelationshipFixtureClass)
class ObjCRelationshipFixtureClass: NSMutableAttributedString, ObjCRelationshipFixtureProtocol {
    func objcRelationshipFixtureMethod() {}
}

/// Its superclass is this image's.
@objc(ObjCRelationshipFixtureSubclass)
final class ObjCRelationshipFixtureSubclass: ObjCRelationshipFixtureClass {}

/// Emitted as a category, since the class is another image's.
extension NSURL: ObjCRelationshipFixtureProtocol {
    func objcRelationshipFixtureMethod() {}
}

/// The relationship table `ObjCInterfaceIndexer` builds when asked to. The
/// event stream is the reference: the table has to answer what a consumer
/// folding the events in arrival order would.
@Suite("ObjC relationship table")
struct ObjCRelationshipTableTests {
    private typealias ClassReference = ObjCRelationshipTable.ClassReference

    private static let fixtureClassName = "ObjCRelationshipFixtureClass"
    private static let fixtureSubclassName = "ObjCRelationshipFixtureSubclass"
    private static let fixtureProtocolName = "ObjCRelationshipFixtureProtocol"
    private static let fixtureBaseProtocolName = "ObjCRelationshipFixtureBaseProtocol"

    // MARK: - Built on Request

    @Test("No table is built unless asked for")
    func tableIsBuiltOnlyOnRequest() async throws {
        let (machO, imagePath) = try ObjCIndexingTests.fixtureImage()

        let plainIndexer = ObjCInterfaceIndexer(machO: machO, imagePath: imagePath)
        try await plainIndexer.prepare()
        #expect(plainIndexer.relationshipTable == nil)

        let recordingIndexer = ObjCInterfaceIndexer(machO: machO, imagePath: imagePath, recordsRelationships: true)
        #expect(recordingIndexer.relationshipTable == nil)
        try await recordingIndexer.prepare()
        #expect(recordingIndexer.relationshipTable != nil)
    }

    /// The event stream is replayed by a second `prepare()`; the table is not
    /// doubled by it.
    @Test("Preparing twice leaves the table of one walk")
    func preparingTwiceRebuildsTheTable() async throws {
        let (machO, imagePath) = try ObjCIndexingTests.fixtureImage()
        let indexer = ObjCInterfaceIndexer(machO: machO, imagePath: imagePath, recordsRelationships: true)
        try await indexer.prepare()
        let firstTable = try #require(indexer.relationshipTable)
        try await indexer.prepare()
        let secondTable = try #require(indexer.relationshipTable)

        #expect(secondTable.classNames == firstTable.classNames)
        #expect(secondTable.protocolNames == firstTable.protocolNames)
        #expect(secondTable.directSubclasses(ofClassNamed: "NSObject") == firstTable.directSubclasses(ofClassNamed: "NSObject"))
        #expect(secondTable.adopters(ofProtocolNamed: Self.fixtureProtocolName) == firstTable.adopters(ofProtocolNamed: Self.fixtureProtocolName))
        #expect(secondTable.refiningProtocolNames(ofProtocolNamed: Self.fixtureBaseProtocolName) == [Self.fixtureProtocolName])
    }

    // MARK: - This Bundle's Image

    /// The category extends CoreFoundation's `NSURL`, and the reference names this
    /// bundle, which declares the category.
    @Test("Adopters lists inline adoptions, then those of categories under the category's image")
    func adoptersListInlineAdoptionsBeforeCategories() async throws {
        let (table, imagePath) = try await Self.fixtureTable()
        #expect(table.adopters(ofProtocolNamed: Self.fixtureProtocolName) == [
            ClassReference(className: Self.fixtureClassName, imagePath: imagePath, isSwiftStable: true),
            ClassReference(className: "NSURL", imagePath: imagePath, isSwiftStable: false),
        ])
        #expect(!table.containsClass(named: "NSURL"))
    }

    /// The class need not be the image's, unlike for what the class itself
    /// adopts.
    @Test("The protocols categories add are found by the class they extend, whichever image declares it")
    func categoryAdoptedProtocolNames() async throws {
        let (table, _) = try await Self.fixtureTable()
        #expect(table.categoryAdoptedProtocolNames(ofClassNamed: "NSURL") == [Self.fixtureProtocolName])
        #expect(table.categoryAdopterNames.contains("NSURL"))
        #expect(table.adoptedProtocolNames(ofClassNamed: "NSURL") == [])
        // The class adopts the protocol itself.
        #expect(table.categoryAdoptedProtocolNames(ofClassNamed: Self.fixtureClassName) == [])
    }

    @Test("A class is found with its superclass, its protocols and its subclasses")
    func classFactsReadBothWays() async throws {
        let (table, imagePath) = try await Self.fixtureTable()
        #expect(table.imagePath == imagePath)
        #expect(table.containsClass(named: Self.fixtureClassName))
        #expect(table.isSwiftStableClass(named: Self.fixtureClassName))
        #expect(table.superclassName(ofClassNamed: Self.fixtureClassName) == "NSMutableAttributedString")
        #expect(table.superclassName(ofClassNamed: Self.fixtureSubclassName) == Self.fixtureClassName)
        #expect(table.adoptedProtocolNames(ofClassNamed: Self.fixtureClassName) == [Self.fixtureProtocolName])
        #expect(table.adoptedProtocolNames(ofClassNamed: Self.fixtureSubclassName) == [])
        #expect(table.directSubclasses(ofClassNamed: Self.fixtureClassName) == [
            ClassReference(className: Self.fixtureSubclassName, imagePath: imagePath, isSwiftStable: true),
        ])
        // The superclass is another image's; its subclass is still found.
        #expect(table.directSubclasses(ofClassNamed: "NSMutableAttributedString").map(\.className) == [Self.fixtureClassName])
    }

    @Test("A protocol is found with the protocols it adopts and those refining it")
    func protocolFactsReadBothWays() async throws {
        let (table, _) = try await Self.fixtureTable()
        #expect(table.adoptedProtocolNames(ofProtocolNamed: Self.fixtureProtocolName) == [Self.fixtureBaseProtocolName])
        #expect(table.adoptedProtocolNames(ofProtocolNamed: Self.fixtureBaseProtocolName) == [])
        #expect(table.refiningProtocolNames(ofProtocolNamed: Self.fixtureBaseProtocolName) == [Self.fixtureProtocolName])
    }

    @Test("Names the image does not have find nothing")
    func unknownNamesFindNothing() async throws {
        let (table, _) = try await Self.fixtureTable()
        #expect(!table.containsClass(named: "NoSuchClass"))
        #expect(!table.isSwiftStableClass(named: "NoSuchClass"))
        #expect(table.superclassName(ofClassNamed: "NoSuchClass") == nil)
        #expect(table.superclassNamesBeyondImage(ofClassNamed: "NoSuchClass") == [])
        #expect(table.adoptedProtocolNames(ofClassNamed: "NoSuchClass") == [])
        #expect(table.categoryAdoptedProtocolNames(ofClassNamed: "NoSuchClass") == [])
        #expect(table.directSubclasses(ofClassNamed: "NoSuchClass") == [])
        #expect(table.adoptedProtocolNames(ofProtocolNamed: "NoSuchProtocol") == nil)
        #expect(table.adopters(ofProtocolNamed: "NoSuchProtocol") == [])
        #expect(table.refiningProtocolNames(ofProtocolNamed: "NoSuchProtocol") == [])
    }

    @Test("The superclasses beyond the image follow the last class the image declares", arguments: [
        fixtureClassName, fixtureSubclassName,
    ])
    func superclassNamesBeyondImage(className: String) async throws {
        let (table, _) = try await Self.fixtureTable()
        #expect(table.superclassNamesBeyondImage(ofClassNamed: className) == ["NSMutableAttributedString", "NSAttributedString", "NSObject"])
    }

    /// No class object of another image can be reached from a file outside a
    /// dyld cache, while the superclass's name is in the file.
    @Test("A standalone file names the superclass beyond it and no further", arguments: [
        fixtureClassName, fixtureSubclassName,
    ])
    func superclassNamesBeyondStandaloneFile(className: String) async throws {
        let (_, imagePath) = try ObjCIndexingTests.fixtureImage()
        let machO: MachOFile = switch try MachOKit.loadFromFile(url: URL(fileURLWithPath: imagePath)) {
        case .machO(let machO):
            machO
        case .fat(let fatFile):
            try #require(try fatFile.machOFiles().first)
        }
        let indexer = ObjCInterfaceIndexer(machO: machO, imagePath: imagePath, recordsRelationships: true)
        try await indexer.prepare()
        let table = try #require(indexer.relationshipTable)
        #expect(table.superclassNamesBeyondImage(ofClassNamed: className) == ["NSMutableAttributedString"])
    }

    private static func fixtureTable() async throws -> (table: ObjCRelationshipTable, imagePath: String) {
        let (machO, imagePath) = try ObjCIndexingTests.fixtureImage()
        let indexer = ObjCInterfaceIndexer(machO: machO, imagePath: imagePath, recordsRelationships: true)
        try await indexer.prepare()
        return (try #require(indexer.relationshipTable), imagePath)
    }

    // MARK: - What a Compiler Does Not Produce

    /// A class can reach one protocol twice: its own adoption reads the class
    /// object's flag, a category's reads `false` when the class it extends
    /// cannot be resolved. Both stay; collapsing them by class name would drop
    /// what the event stream reports.
    @Test("References differing only in isSwiftStable are both kept")
    func referencesDifferingInSwiftStabilityAreKept() {
        var builder = ObjCRelationshipTable.Builder(imagePath: "/fixture/Image")
        builder.recordClass(named: "BridgedClass", superclassName: nil, adoptedProtocolNames: ["FixtureProtocol"], isSwiftStable: true)
        builder.recordCategory(named: "BridgedClass(Category1)", ofClassNamed: "BridgedClass", adoptedProtocolNames: ["FixtureProtocol"], isSwiftStable: false)
        let table = builder.makeTable { _ in [] }
        #expect(table.adopters(ofProtocolNamed: "FixtureProtocol") == [
            ClassReference(className: "BridgedClass", imagePath: "/fixture/Image", isSwiftStable: true),
            ClassReference(className: "BridgedClass", imagePath: "/fixture/Image", isSwiftStable: false),
        ])
    }

    @Test("Identical references collapse into the first")
    func identicalReferencesCollapse() {
        var builder = ObjCRelationshipTable.Builder(imagePath: "/fixture/Image")
        for className in ["First", "Second", "First"] {
            builder.recordClass(named: className, superclassName: "Superclass", adoptedProtocolNames: ["FixtureProtocol"], isSwiftStable: false)
        }
        builder.recordCategory(named: "Second(Category2)", ofClassNamed: "Second", adoptedProtocolNames: ["FixtureProtocol"], isSwiftStable: false)
        for _ in 0 ..< 2 {
            builder.recordProtocol(named: "RefiningProtocol", adoptedProtocolNames: ["FixtureProtocol", "FixtureProtocol"])
        }
        let table = builder.makeTable { _ in [] }
        #expect(table.classNames == ["First", "Second"])
        #expect(table.directSubclasses(ofClassNamed: "Superclass").map(\.className) == ["First", "Second"])
        #expect(table.adopters(ofProtocolNamed: "FixtureProtocol").map(\.className) == ["First", "Second"])
        #expect(table.protocolNames == ["RefiningProtocol"])
        #expect(table.refiningProtocolNames(ofProtocolNamed: "FixtureProtocol") == ["RefiningProtocol"])
    }

    /// The linker merges a category into a class of the same image, so no
    /// library built with the defaults has a class with both.
    @Test("What several categories add is listed once each, in their order, apart from what the class adopts")
    func categoryAdoptionsKeepTheirOrder() {
        var builder = ObjCRelationshipTable.Builder(imagePath: "/fixture/Image")
        builder.recordClass(named: "Extended", superclassName: nil, adoptedProtocolNames: ["Inline", "Shared"], isSwiftStable: false)
        builder.recordCategory(named: "Extended(Category3)", ofClassNamed: "Extended", adoptedProtocolNames: ["Second", "Shared"], isSwiftStable: false)
        builder.recordCategory(named: "Other(Category4)", ofClassNamed: "Other", adoptedProtocolNames: ["Elsewhere"], isSwiftStable: false)
        builder.recordCategory(named: "Extended(Category5)", ofClassNamed: "Extended", adoptedProtocolNames: ["First", "Second"], isSwiftStable: false)
        builder.recordCategory(named: "MethodsOnly(Category6)", ofClassNamed: "MethodsOnly", adoptedProtocolNames: [], isSwiftStable: false)
        let table = builder.makeTable { _ in [] }
        #expect(table.categoryAdoptedProtocolNames(ofClassNamed: "Extended") == ["Second", "Shared", "First"])
        #expect(table.adoptedProtocolNames(ofClassNamed: "Extended") == ["Inline", "Shared"])
        #expect(table.categoryAdoptedProtocolNames(ofClassNamed: "Other") == ["Elsewhere"])
        #expect(table.categoryAdopterNames == ["Extended", "Other"])
        #expect(table.categorizedClassNames == ["Extended", "Other", "MethodsOnly"])
        #expect(table.categoryNames(ofClassNamed: "Extended") == ["Extended(Category3)", "Extended(Category5)"])
        #expect(table.categoryNames(ofClassNamed: "MethodsOnly") == ["MethodsOnly(Category6)"])
        #expect(table.categoryNames(ofClassNamed: "Uncategorized").isEmpty)
    }

    @Test("Every category of the image is filed under the class it extends")
    func categoriesAreFiledUnderTheirClass() async throws {
        let (machO, imagePath) = try ObjCIndexingTests.fixtureImage()
        let indexer = ObjCInterfaceIndexer(machO: machO, imagePath: imagePath, recordsRelationships: true)
        try await indexer.prepare()
        let table = try #require(indexer.relationshipTable)
        #expect(table.categoryNames(ofClassNamed: "NSURL").contains { $0.hasPrefix("NSURL(") })
        #expect(Set(table.categorizedClassNames.flatMap(table.categoryNames(ofClassNamed:))) == Set(indexer.categoryNames))
        for className in table.categorizedClassNames {
            for categoryName in table.categoryNames(ofClassNamed: className) {
                #expect(indexer.categoryRecord(forName: categoryName)?.className == className)
            }
        }
    }

    // MARK: - Supplied Classes

    /// Foundation's classes have class objects, so a stand-in takes one's
    /// `class_ro_t` and supplies it again under another name.
    @Test("Supplied classes are in the table, after the listed ones")
    func suppliedClassesAreRecorded() async throws {
        let machO = try Self.dyldCacheFile(named: "Foundation")
        let plainIndexer = ObjCInterfaceIndexer(machO: machO, imagePath: machO.imagePath)
        try await plainIndexer.prepare()
        let sourceRecord = try #require(plainIndexer.classRecord(forName: "NSBlockOperation"))
        let sourceClass = try #require(sourceRecord.objcClass as? ObjCClass64)
        let readOnlyData = try #require(sourceClass.classROData(in: machO))

        func standIn(_ name: String, superClassName: String?) -> ObjCSuppliedClass {
            ObjCSuppliedClass(name: name, superClassName: superClassName, readOnlyDataOffset: readOnlyData.offset, kind: .genericSwiftClass)
        }
        let suppliedClasses = [
            standIn("SuppliedSubclass", superClassName: "SuppliedClass"),
            standIn("SuppliedClass", superClassName: "NSOperation"),
            standIn("SuppliedOrphan", superClassName: "NoSuchSuperclass"),
            standIn("SuppliedCycleFirst", superClassName: "SuppliedCycleSecond"),
            standIn("SuppliedCycleSecond", superClassName: "SuppliedCycleFirst"),
        ]
        let collector = ObjCIndexingTests.EventCollector()
        let indexer = ObjCInterfaceIndexer(
            machO: machO,
            imagePath: machO.imagePath,
            suppliedClasses: suppliedClasses,
            recordsRelationships: true,
            eventHandler: { event in collector.record(event) }
        )
        try await indexer.prepare()
        let table = try #require(indexer.relationshipTable)

        #expect(Array(table.classNames.suffix(suppliedClasses.count)) == suppliedClasses.map(\.name))
        #expect(table.isSwiftStableClass(named: "SuppliedClass"))
        #expect(table.superclassName(ofClassNamed: "SuppliedSubclass") == "SuppliedClass")
        #expect(table.directSubclasses(ofClassNamed: "NSOperation").last == ClassReference(className: "SuppliedClass", imagePath: machO.imagePath, isSwiftStable: true))
        #expect(table.superclassNamesBeyondImage(ofClassNamed: "SuppliedSubclass") == ["NSObject"])
        #expect(table.superclassNamesBeyondImage(ofClassNamed: "SuppliedOrphan") == ["NoSuchSuperclass"])
        #expect(table.superclassNamesBeyondImage(ofClassNamed: "SuppliedCycleFirst") == [])
        Self.expectTable(table, answersLike: collector.events)
    }

    // MARK: - Whole Images

    @Test("AppKit's table, read from the dyld cache file, answers what the event stream folds into")
    func appKitFileTableMatchesEvents() async throws {
        try await Self.expectTableMatchesEvents(of: try Self.dyldCacheFile(named: "AppKit"))
    }

    @Test("AppKit's table, read from the loaded image, answers what the event stream folds into")
    func appKitImageTableMatchesEvents() async throws {
        let path = "/System/Library/Frameworks/AppKit.framework/AppKit"
        _ = try #require(dlopen(path, RTLD_NOW), "cannot load \(path)")
        try await Self.expectTableMatchesEvents(of: try #require(MachOImage(name: "AppKit")))
    }

    private static func expectTableMatchesEvents<MachO: ObjCMetadataSource>(of machO: MachO) async throws {
        let collector = ObjCIndexingTests.EventCollector()
        let imagePath = "/fixture/AppKit"
        let indexer = ObjCInterfaceIndexer(
            machO: machO,
            imagePath: imagePath,
            recordsRelationships: true,
            eventHandler: { event in collector.record(event) }
        )
        try await indexer.prepare()
        let table = try #require(indexer.relationshipTable)

        #expect(table.directSubclasses(ofClassNamed: "NSView").count > 100)
        #expect(table.superclassNamesBeyondImage(ofClassNamed: "NSButton") == ["NSObject"])
        expectTable(table, answersLike: collector.events)

        // The records and the chains read off the class objects, for every
        // class and protocol.
        #expect(Set(table.classNames) == Set(indexer.classNames))
        #expect(table.classNames.count == indexer.classNames.count)
        #expect(Set(table.protocolNames) == Set(indexer.protocolNames))
        #expect(table.protocolNames.count == indexer.protocolNames.count)
        var mismatchingNames: [String] = []
        for className in table.classNames {
            let record = try #require(indexer.classRecord(forName: className))
            var chain = [className]
            while let superclassName = table.superclassName(ofClassNamed: chain[chain.count - 1]), table.containsClass(named: superclassName) {
                chain.append(superclassName)
            }
            chain += table.superclassNamesBeyondImage(ofClassNamed: className)
            if chain != indexer.superclassNames(ofClassNamed: className)
                || table.superclassName(ofClassNamed: className) != record.superclassName
                || table.adoptedProtocolNames(ofClassNamed: className) != record.adoptedProtocolNames
                || table.isSwiftStableClass(named: className) != record.isSwiftStable {
                mismatchingNames.append(className)
            }
        }
        for protocolName in table.protocolNames {
            let adoptedProtocolNames = indexer.protocolRecord(forName: protocolName)?.adoptedProtocolNames
            let refinesItsProtocols = adoptedProtocolNames?.allSatisfy { table.refiningProtocolNames(ofProtocolNamed: $0).contains(protocolName) }
            let isRefinedByItsProtocols = table.refiningProtocolNames(ofProtocolNamed: protocolName).allSatisfy {
                indexer.protocolRecord(forName: $0)?.adoptedProtocolNames.contains(protocolName) == true
            }
            if table.adoptedProtocolNames(ofProtocolNamed: protocolName) != adoptedProtocolNames || refinesItsProtocols != true || !isRefinedByItsProtocols {
                mismatchingNames.append(protocolName)
            }
        }
        #expect(mismatchingNames.isEmpty, "\(mismatchingNames.count) differ: \(mismatchingNames.prefix(10))")
    }

    /// Compares the subclasses of every class and the adopters of every
    /// protocol that the table or the events name.
    private static func expectTable(_ table: ObjCRelationshipTable, answersLike events: [ObjCIndexingEvent]) {
        var classNames = Set(table.classNames)
        classNames.formUnion(table.classNames.compactMap { table.superclassName(ofClassNamed: $0) })
        var protocolNames = Set(table.protocolNames)
        protocolNames.formUnion(table.classNames.flatMap { table.adoptedProtocolNames(ofClassNamed: $0) })
        var categoryAdoptedProtocolNames: [String: [String]] = [:]
        for event in events {
            switch event {
            case .progress:
                continue
            case .subclassIndexed(let className, let superclass, _, _):
                classNames.formUnion([className, superclass])
            case .conformanceIndexed(let className, let protocolName, _, _):
                classNames.insert(className)
                protocolNames.insert(protocolName)
            case .categoryConformanceIndexed(let className, let protocolName, _, _):
                classNames.insert(className)
                protocolNames.insert(protocolName)
                if categoryAdoptedProtocolNames[className]?.contains(protocolName) != true {
                    categoryAdoptedProtocolNames[className, default: []].append(protocolName)
                }
            }
        }

        func references(_ references: [ObjCIndexingTests.RelationshipTables.ClassReference]) -> [ClassReference] {
            references.map { ClassReference(className: $0.className, imagePath: $0.imagePath, isSwiftStable: $0.isSwiftStable) }
        }
        let foldedTables = ObjCIndexingTests.RelationshipTables(events: events)
        let mismatchingClassNames = classNames.filter {
            table.directSubclasses(ofClassNamed: $0) != references(foldedTables.subclasses(of: $0))
                || table.categoryAdoptedProtocolNames(ofClassNamed: $0) != categoryAdoptedProtocolNames[$0] ?? []
        }
        let mismatchingProtocolNames = protocolNames.filter {
            table.adopters(ofProtocolNamed: $0) != references(foldedTables.conformingClasses(toProtocol: $0))
        }
        #expect(!classNames.isEmpty)
        #expect(!protocolNames.isEmpty)
        #expect(Set(table.categoryAdopterNames) == Set(categoryAdoptedProtocolNames.keys))
        #expect(table.categoryAdopterNames.count == categoryAdoptedProtocolNames.count)
        #expect(mismatchingClassNames.isEmpty, "\(mismatchingClassNames.count) of \(classNames.count) differ: \(mismatchingClassNames.sorted().prefix(10))")
        #expect(mismatchingProtocolNames.isEmpty, "\(mismatchingProtocolNames.count) of \(protocolNames.count) differ: \(mismatchingProtocolNames.sorted().prefix(10))")
    }

    /// An image of the running system's dyld cache, read from the file.
    private static func dyldCacheFile(named imageName: String) throws -> MachOFile {
        let cacheURL = try #require(DyldCache.host?.url)
        return try #require(try DyldCache(url: cacheURL).machOFile(by: .name(imageName)), "no \(imageName) in the dyld cache file")
    }
}
