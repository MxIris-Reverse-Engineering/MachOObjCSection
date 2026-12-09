import Testing
import Foundation
import MachOKit
import MachOObjCSection
import ObjCDump
import ObjCMetadataSource
internal import MachOKitExtensions
@testable import ObjCIndexing

/// The on-demand parsing of the proposal on slimming the indexes: every
/// class, protocol and category parsed when asked for comes out equal to what
/// `prepare()` read and kept, with or without a session, from one task or
/// many; the records carry what the kept information said; and the parsed
/// member arrays are allocated for their elements.
///
/// The comparison runs over every class, protocol and category of Foundation,
/// AppKit and CoreData mapped into this process, and of Foundation read from
/// the dyld shared cache on disk.
@Suite("ObjC on-demand resolution", .serialized)
struct ObjCOnDemandResolutionTests {
    static let frameworkNames = ["Foundation", "AppKit", "CoreData"]

    // MARK: - Equal to What prepare() Kept

    @Test("Every class's chain parsed on demand equals the one prepare() kept", arguments: frameworkNames)
    func classInfoChainsMatchPrepare(frameworkName: String) async throws {
        let indexer = try await PreparedIndexers.indexer(forFrameworkNamed: frameworkName)
        Self.expectClassInfoChainsMatchPrepare(in: indexer, session: nil)
    }

    @Test("Every protocol and category parsed on demand equals the one prepare() kept", arguments: frameworkNames)
    func protocolAndCategoryInfosMatchPrepare(frameworkName: String) async throws {
        let indexer = try await PreparedIndexers.indexer(forFrameworkNamed: frameworkName)
        Self.expectProtocolAndCategoryInfosMatchPrepare(in: indexer, session: nil)
    }

    @Test("Parsing on demand from a dyld cache file equals what prepare() kept")
    func dyldCacheFileMatchesPrepare() async throws {
        let cacheURL = try #require(DyldCache.host?.url)
        let machO = try #require(try DyldCache(url: cacheURL).machOFile(by: .name("Foundation")))
        let indexer = ObjCInterfaceIndexer(machO: machO, imagePath: machO.imagePath)
        try await indexer.prepare()

        Self.expectClassInfoChainsMatchPrepare(in: indexer, session: nil)
        Self.expectProtocolAndCategoryInfosMatchPrepare(in: indexer, session: nil)
        Self.expectSuperclassNamesMatchChains(in: indexer)

        let session = ObjCResolutionSession()
        Self.expectClassInfoChainsMatchPrepare(in: indexer, session: session)
        Self.expectProtocolAndCategoryInfosMatchPrepare(in: indexer, session: session)
        #expect(session.cachedValueCount > 0)
    }

    // MARK: - Records

    @Test("The records carry what the kept information says", arguments: frameworkNames)
    func recordsMatchPrepare(frameworkName: String) async throws {
        let indexer = try await PreparedIndexers.indexer(forFrameworkNamed: frameworkName)
        let classNames = indexer.classNames
        try #require(!classNames.isEmpty)

        var mismatchingNames: [String] = []
        for name in classNames {
            guard let group = indexer.classGroup(forName: name) else {
                if indexer.classRecord(forName: name) != nil { mismatchingNames.append(name) }
                continue
            }
            guard let record = indexer.classRecord(forName: name), let info = group.info.first else {
                mismatchingNames.append(name)
                continue
            }
            if record.name != info.name
                || record.objcClass.offset != group.objcClass.offset
                || record.superclassName != info.superClassName
                || record.adoptedProtocolNames != info.protocols.map(\.name)
                || record.isSwiftStable != group.objcClass.isSwiftStable {
                mismatchingNames.append(name)
            }
        }
        for name in indexer.protocolNames {
            guard let group = indexer.protocolGroup(forName: name), let record = indexer.protocolRecord(forName: name),
                  record.name == group.info.name,
                  record.objcProtocol.offset == group.objcProtocol.offset,
                  record.adoptedProtocolNames == group.info.protocols.map(\.name)
            else {
                mismatchingNames.append(name)
                continue
            }
        }
        for name in indexer.categoryNames {
            guard let group = indexer.categoryGroup(forName: name), let record = indexer.categoryRecord(forName: name),
                  record.uniqueName == group.info.uniqueName,
                  record.objcCategory.offset == group.objcCategory.offset,
                  record.className == group.info.className,
                  record.adoptedProtocolNames == group.info.protocols.map(\.name),
                  !record.isAttributedToSuppliedClass
            else {
                mismatchingNames.append(name)
                continue
            }
        }
        #expect(mismatchingNames.isEmpty, "\(mismatchingNames.count) records differ: \(mismatchingNames.prefix(10))")

        #expect(indexer.classRecord(forName: "NoSuchClassOfThisImage") == nil)
        #expect(indexer.protocolRecord(forName: "NoSuchProtocolOfThisImage") == nil)
        #expect(indexer.categoryRecord(forName: "NoSuchClass(NoSuchCategory)") == nil)
        #expect(indexer.suppliedClassRecord(forName: "NoSuchClassOfThisImage") == nil)
        #expect(indexer.classInfoChain(forName: "NoSuchClassOfThisImage") == nil)
        #expect(indexer.suppliedClassInfoChain(forName: "NoSuchClassOfThisImage") == nil)
        #expect(indexer.protocolInfo(forName: "NoSuchProtocolOfThisImage") == nil)
        #expect(indexer.categoryInfo(forName: "NoSuchClass(NoSuchCategory)") == nil)
        #expect(indexer.superclassNames(ofClassNamed: "NoSuchClassOfThisImage").isEmpty)
    }

    @Test("The chain's names read without parsing equal the parsed chain's", arguments: frameworkNames)
    func superclassNamesMatchChains(frameworkName: String) async throws {
        let indexer = try await PreparedIndexers.indexer(forFrameworkNamed: frameworkName)
        Self.expectSuperclassNamesMatchChains(in: indexer)
    }

    // MARK: - Sessions

    /// One session for the whole image, as a corpus build uses it, read
    /// twice: the first pass fills it, the second reads from it.
    @Test("A session gives the same results as none, and keeps superclasses", arguments: frameworkNames)
    func sessionMatchesNoSession(frameworkName: String) async throws {
        let indexer = try await PreparedIndexers.indexer(forFrameworkNamed: frameworkName)
        let session = ObjCResolutionSession()

        Self.expectClassInfoChainsMatchPrepare(in: indexer, session: session)
        Self.expectProtocolAndCategoryInfosMatchPrepare(in: indexer, session: session)
        let cachedValueCount = session.cachedValueCount
        #expect(cachedValueCount > 0)

        Self.expectClassInfoChainsMatchPrepare(in: indexer, session: session)
        Self.expectProtocolAndCategoryInfosMatchPrepare(in: indexer, session: session)
        #expect(session.cachedValueCount == cachedValueCount)
    }

    /// The session keeps a class's superclasses, not the class itself.
    @Test("A session keeps the superclasses, not the class asked for")
    func sessionKeepsOnlySuperclasses() async throws {
        let indexer = try await PreparedIndexers.indexer(forFrameworkNamed: "Foundation")
        let session = ObjCResolutionSession()
        let chain = try #require(indexer.classInfoChain(forName: "NSMutableString", in: session))
        #expect(chain.first?.name == "NSMutableString")
        #expect(session.cachedValueCount == chain.count - 1)
    }

    /// A session released after a batch frees what it kept.
    @Test("A session goes when the caller lets it go")
    func sessionIsReleased() async throws {
        let indexer = try await PreparedIndexers.indexer(forFrameworkNamed: "Foundation")
        weak var releasedSession: ObjCResolutionSession?
        do {
            let session = ObjCResolutionSession()
            releasedSession = session
            _ = indexer.classInfoChain(forName: "NSMutableString", in: session)
            _ = indexer.protocolInfo(forName: "NSCopying", in: session)
            #expect(session.cachedValueCount > 0)
        }
        #expect(releasedSession == nil)
    }

    // MARK: - Concurrency

    /// Every class, protocol and category parsed from its own task, all
    /// sharing one session, against what `prepare()` kept. Run under
    /// `--sanitize=thread` as well.
    @Test("Parsing from many tasks at once, sharing a session, equals parsing one at a time", arguments: frameworkNames)
    func concurrentResolutionMatchesPrepare(frameworkName: String) async throws {
        let indexer = try await PreparedIndexers.indexer(forFrameworkNamed: frameworkName)
        let session = ObjCResolutionSession()
        let classNames = indexer.classNames
        let protocolNames = indexer.protocolNames
        let categoryNames = indexer.categoryNames

        let mismatchingNames = await withTaskGroup(of: String?.self) { group in
            for name in classNames {
                group.addTask {
                    indexer.classInfoChain(forName: name, in: session) == indexer.classGroup(forName: name)?.info ? nil : name
                }
            }
            for name in protocolNames {
                group.addTask {
                    indexer.protocolInfo(forName: name, in: session) == indexer.protocolGroup(forName: name)?.info ? nil : name
                }
            }
            for name in categoryNames {
                group.addTask {
                    indexer.categoryInfo(forName: name, in: session) == indexer.categoryGroup(forName: name)?.info ? nil : name
                }
            }
            for name in classNames {
                group.addTask {
                    indexer.superclassNames(ofClassNamed: name) == indexer.classGroup(forName: name)?.info.map(\.name) ? nil : name
                }
            }
            var mismatchingNames: [String] = []
            for await name in group {
                if let name { mismatchingNames.append(name) }
            }
            return mismatchingNames
        }
        #expect(mismatchingNames.isEmpty, "\(mismatchingNames.count) differ: \(mismatchingNames.prefix(10))")
        #expect(session.cachedValueCount > 0)
    }

    // MARK: - Supplied Classes

    /// Foundation's classes have class objects, so stand-ins take one's
    /// `class_ro_t` and supply it again under other names: one whose
    /// superclass is a listed class, a supplied subclass of it, a cycle, and
    /// one whose superclass the indexer does not know.
    @Test("A supplied class's chain parsed on demand equals the one prepare() kept")
    func suppliedClassInfoChainsMatchPrepare() async throws {
        let machO = try #require(MachOImage(name: "Foundation"))
        let plainIndexer = try await PreparedIndexers.indexer(forFrameworkNamed: "Foundation")

        let source = try #require(plainIndexer.classNames.sorted().lazy.compactMap { className -> (ObjCClass64, String)? in
            guard let group = plainIndexer.classGroup(forName: className),
                  let objcClass = group.objcClass as? ObjCClass64,
                  let info = group.info.first,
                  !info.protocols.isEmpty, !info.ivars.isEmpty, !info.methods.isEmpty,
                  let superClassName = info.superClassName,
                  plainIndexer.classGroup(forName: superClassName) != nil
            else { return nil }
            return (objcClass, superClassName)
        }.first)
        let (sourceClass, sourceSuperclassName) = source
        let readOnlyData = try #require(Self.readOnlyData(of: sourceClass, in: machO))
        let (metaclassImage, metaclass) = try #require(sourceClass.metaClass(in: machO))
        let metaclassReadOnlyData = try #require(Self.readOnlyData(of: metaclass, in: metaclassImage))

        func standIn(_ name: String, superClassName: String?) -> ObjCSuppliedClass {
            ObjCSuppliedClass(
                name: name,
                superClassName: superClassName,
                readOnlyDataOffset: readOnlyData.offset,
                metaclassReadOnlyDataOffset: metaclassReadOnlyData.offset,
                kind: .swiftClassWithResilientAncestry
            )
        }
        let suppliedClasses = [
            standIn("SuppliedStandInSubclass", superClassName: "SuppliedStandIn"),
            standIn("SuppliedStandIn", superClassName: sourceSuperclassName),
            standIn("SuppliedCycleFirst", superClassName: "SuppliedCycleSecond"),
            standIn("SuppliedCycleSecond", superClassName: "SuppliedCycleFirst"),
            standIn("SuppliedOrphan", superClassName: "NoSuchSuperclass"),
        ]
        let indexer = ObjCInterfaceIndexer(machO: machO, imagePath: machO.imagePath, suppliedClasses: suppliedClasses)
        try await indexer.prepare()

        let session = ObjCResolutionSession()
        for suppliedClass in suppliedClasses {
            let name = suppliedClass.name
            let group = try #require(indexer.suppliedClassGroup(forName: name))
            let record = try #require(indexer.suppliedClassRecord(forName: name))
            #expect(indexer.suppliedClassInfoChain(forName: name) == group.info, "\(name)")
            #expect(indexer.suppliedClassInfoChain(forName: name, in: session) == group.info, "\(name)")
            #expect(indexer.superclassNames(ofClassNamed: name) == group.info.map(\.name), "\(name)")
            #expect(record.suppliedClass == group.suppliedClass)
            #expect(record.superclassName == group.info.first?.superClassName)
            #expect(record.adoptedProtocolNames == group.info.first?.protocols.map(\.name))
            #expect(record.ivarNamesWithUnknownOffset == group.ivarNamesWithUnknownOffset)
            #expect(indexer.classRecord(forName: name) == nil)
            #expect(indexer.classInfoChain(forName: name) == nil)
        }
        // Read again from the session, the supplied superclass and the
        // listed chain included.
        for suppliedClass in suppliedClasses {
            let group = try #require(indexer.suppliedClassGroup(forName: suppliedClass.name))
            #expect(indexer.suppliedClassInfoChain(forName: suppliedClass.name, in: session) == group.info)
        }
        #expect(session.cachedValueCount > 0)
    }

    // MARK: - Allocation

    /// Every member array of every parsed info — the protocols' expanded
    /// down the protocol tree — has the capacity a fresh array of its
    /// elements has.
    @Test("Parsed member arrays are allocated for their elements", arguments: frameworkNames)
    func parsedArraysHoldNoSlack(frameworkName: String) async throws {
        let indexer = try await PreparedIndexers.indexer(forFrameworkNamed: frameworkName)
        var audit = CapacityAudit()
        for name in indexer.classNames {
            for classInfo in indexer.classInfoChain(forName: name) ?? [] {
                audit.inspect(classInfo)
            }
        }
        for name in indexer.protocolNames {
            if let protocolInfo = indexer.protocolInfo(forName: name) {
                audit.inspect(protocolInfo, owner: name)
            }
        }
        for name in indexer.categoryNames {
            if let categoryInfo = indexer.categoryInfo(forName: name) {
                audit.inspect(categoryInfo)
            }
        }
        try #require(audit.inspectedArrayCount > 0)
        #expect(audit.slackArrays.isEmpty, "\(audit.slackArrays.count) of \(audit.inspectedArrayCount) arrays have slack: \(audit.slackArrays.prefix(10))")
    }

    // MARK: - Shared Checks

    private static func expectClassInfoChainsMatchPrepare<MachO: ObjCMetadataSource>(
        in indexer: ObjCInterfaceIndexer<MachO>,
        session: ObjCResolutionSession?
    ) {
        let classNames = indexer.classNames
        var comparedCount = 0
        var mismatchingNames: [String] = []
        for name in classNames {
            guard let group = indexer.classGroup(forName: name) else { continue }
            comparedCount += 1
            if indexer.classInfoChain(forName: name, in: session) != group.info {
                mismatchingNames.append(name)
            }
        }
        #expect(comparedCount > 0)
        #expect(mismatchingNames.isEmpty, "\(mismatchingNames.count) of \(comparedCount) chains differ: \(mismatchingNames.prefix(10))")
    }

    private static func expectProtocolAndCategoryInfosMatchPrepare<MachO: ObjCMetadataSource>(
        in indexer: ObjCInterfaceIndexer<MachO>,
        session: ObjCResolutionSession?
    ) {
        var mismatchingNames: [String] = []
        let protocolNames = indexer.protocolNames
        for name in protocolNames where indexer.protocolInfo(forName: name, in: session) != indexer.protocolGroup(forName: name)?.info {
            mismatchingNames.append(name)
        }
        let categoryNames = indexer.categoryNames
        for name in categoryNames where indexer.categoryInfo(forName: name, in: session) != indexer.categoryGroup(forName: name)?.info {
            mismatchingNames.append(name)
        }
        #expect(!protocolNames.isEmpty)
        #expect(!categoryNames.isEmpty)
        #expect(mismatchingNames.isEmpty, "\(mismatchingNames.count) of \(protocolNames.count + categoryNames.count) differ: \(mismatchingNames.prefix(10))")
    }

    private static func expectSuperclassNamesMatchChains<MachO: ObjCMetadataSource>(in indexer: ObjCInterfaceIndexer<MachO>) {
        var comparedCount = 0
        var mismatchingNames: [String] = []
        for name in indexer.classNames {
            guard let group = indexer.classGroup(forName: name) else { continue }
            comparedCount += 1
            if indexer.superclassNames(ofClassNamed: name) != group.info.map(\.name) {
                mismatchingNames.append(name)
            }
        }
        #expect(comparedCount > 0)
        #expect(mismatchingNames.isEmpty, "\(mismatchingNames.count) of \(comparedCount) differ: \(mismatchingNames.prefix(10))")
    }

    private static func readOnlyData(of objcClass: ObjCClass64, in image: MachOImage) -> ObjCClassROData64? {
        if let readOnlyData = objcClass.classROData(in: image) {
            return readOnlyData
        }
        guard let readWriteData = objcClass.classRWData(in: image) else { return nil }
        return readWriteData.classROData(in: image) ?? readWriteData.ext(in: image)?.classROData(in: image)
    }
}

// MARK: - Prepared Indexers

/// One prepared indexer per framework for the whole suite: preparing AppKit
/// takes seconds, and every test only reads.
private enum PreparedIndexers {
    private static let lock = NSLock()

    nonisolated(unsafe) private static var preparations: [String: Task<ObjCInterfaceIndexer<MachOImage>, any Error>] = [:]

    static func indexer(forFrameworkNamed frameworkName: String) async throws -> ObjCInterfaceIndexer<MachOImage> {
        try await preparation(forFrameworkNamed: frameworkName).value
    }

    private static func preparation(forFrameworkNamed frameworkName: String) -> Task<ObjCInterfaceIndexer<MachOImage>, any Error> {
        lock.lock()
        defer { lock.unlock() }
        if let preparation = preparations[frameworkName] {
            return preparation
        }
        let preparation = Task {
            let path = "/System/Library/Frameworks/\(frameworkName).framework/\(frameworkName)"
            _ = try #require(dlopen(path, RTLD_NOW), "cannot load \(path)")
            let machO = try #require(MachOImage(name: frameworkName))
            let indexer = ObjCInterfaceIndexer(machO: machO, imagePath: machO.imagePath)
            try await indexer.prepare()
            return indexer
        }
        preparations[frameworkName] = preparation
        return preparation
    }
}

// MARK: - Capacity Audit

/// Collects the member arrays whose capacity exceeds what a fresh array of
/// their elements gets.
private struct CapacityAudit {
    private(set) var inspectedArrayCount = 0

    private(set) var slackArrays: [String] = []

    mutating func inspect(_ classInfo: ObjCClassInfo) {
        let owner = classInfo.name
        inspect(classInfo.protocols, named: "protocols", of: owner)
        inspect(classInfo.ivars, named: "ivars", of: owner)
        inspect(classInfo.classProperties, named: "classProperties", of: owner)
        inspect(classInfo.properties, named: "properties", of: owner)
        inspect(classInfo.classMethods, named: "classMethods", of: owner)
        inspect(classInfo.methods, named: "methods", of: owner)
        for protocolInfo in classInfo.protocols {
            inspect(protocolInfo, owner: "\(owner) <\(protocolInfo.name)>")
        }
    }

    mutating func inspect(_ protocolInfo: ObjCProtocolInfo, owner: String) {
        inspect(protocolInfo.protocols, named: "protocols", of: owner)
        inspect(protocolInfo.classProperties, named: "classProperties", of: owner)
        inspect(protocolInfo.properties, named: "properties", of: owner)
        inspect(protocolInfo.classMethods, named: "classMethods", of: owner)
        inspect(protocolInfo.methods, named: "methods", of: owner)
        inspect(protocolInfo.optionalClassMethods, named: "optionalClassMethods", of: owner)
        inspect(protocolInfo.optionalMethods, named: "optionalMethods", of: owner)
        for referencedProtocolInfo in protocolInfo.protocols {
            inspect(referencedProtocolInfo, owner: "\(owner) <\(referencedProtocolInfo.name)>")
        }
    }

    mutating func inspect(_ categoryInfo: ObjCCategoryInfo) {
        let owner = categoryInfo.uniqueName
        inspect(categoryInfo.protocols, named: "protocols", of: owner)
        inspect(categoryInfo.classProperties, named: "classProperties", of: owner)
        inspect(categoryInfo.properties, named: "properties", of: owner)
        inspect(categoryInfo.classMethods, named: "classMethods", of: owner)
        inspect(categoryInfo.methods, named: "methods", of: owner)
        for protocolInfo in categoryInfo.protocols {
            inspect(protocolInfo, owner: "\(owner) <\(protocolInfo.name)>")
        }
    }

    private mutating func inspect<Element>(_ array: [Element], named arrayName: String, of owner: String) {
        inspectedArrayCount += 1
        var freshArray: [Element] = []
        freshArray.reserveCapacity(array.count)
        if array.capacity != freshArray.capacity {
            slackArrays.append("\(owner).\(arrayName): \(array.count) elements, capacity \(array.capacity), fresh \(freshArray.capacity)")
        }
    }
}
