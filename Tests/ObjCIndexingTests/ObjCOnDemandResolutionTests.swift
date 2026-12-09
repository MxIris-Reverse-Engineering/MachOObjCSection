import Testing
import Foundation
import MachOKit
import MachOObjCSection
import ObjCDump
import ObjCMetadataSource
internal import MachOKitExtensions
@testable import ObjCIndexing

/// The on-demand parsing of the proposal on slimming the indexes: every
/// class, protocol and category parsed when asked for is what its record
/// says, read the way the metadata source reads it, with or without a
/// session, from one task or many; and the parsed member arrays are
/// allocated for their elements.
///
/// The indexer keeps no member, so these tests compare the parsing with the
/// metadata source read directly; that the printed output did not change
/// when the indexer stopped keeping members is checked by
/// `PrintOutputSnapshotTests` against the output of the build before.
///
/// The comparison runs over every class, protocol and category of Foundation,
/// AppKit and CoreData mapped into this process, and of Foundation read from
/// the dyld shared cache on disk.
///
/// A comparison of two readings made at different times — a reading against
/// one a session kept, against the same parsed earlier one at a time, a chain
/// against its superclass's chain parsed later — holds in file mode for every
/// class, but in image mode only for the classes
/// ``classNamesReadingAlike(in:machO:)`` returns: the Swift runtime can lay a
/// Swift class out between the two readings (`RuntimeLaidOutClassTests`). The
/// Swift classes are compared across readings in Foundation's file; reading
/// AppKit and CoreData from the file too would take ten times as long.
@Suite("ObjC on-demand resolution", .serialized)
struct ObjCOnDemandResolutionTests {
    static let frameworkNames = ["Foundation", "AppKit", "CoreData"]

    // MARK: - What the Records Say

    @Test("Every class's chain is the class's own information, then its superclasses'", arguments: frameworkNames)
    func classInfoChainsAreTheClassAndItsSuperclasses(frameworkName: String) async throws {
        let (indexer, machO) = try await PreparedIndexers.indexer(forFrameworkNamed: frameworkName)
        Self.expectClassInfoChainsFollowRecords(in: indexer, machO: machO, comparingParsedInfoOf: Self.classNamesReadingAlike(in: indexer, machO: machO))
    }

    @Test("Every protocol and category parsed on demand is what its record names", arguments: frameworkNames)
    func protocolAndCategoryInfosFollowRecords(frameworkName: String) async throws {
        let (indexer, machO) = try await PreparedIndexers.indexer(forFrameworkNamed: frameworkName)
        Self.expectProtocolAndCategoryInfosFollowRecords(in: indexer, machO: machO)
    }

    /// Every class compared across readings, the Swift ones included.
    @Test("Parsing on demand from a dyld cache file follows the records")
    func dyldCacheFileFollowsRecords() async throws {
        let (indexer, machO) = try await PreparedIndexers.fileIndexer(forFrameworkNamed: "Foundation")
        let classNames = Set(indexer.classNames)

        Self.expectClassInfoChainsFollowRecords(in: indexer, machO: machO, comparingParsedInfoOf: classNames)
        Self.expectProtocolAndCategoryInfosFollowRecords(in: indexer, machO: machO)
        Self.expectSuperclassNamesMatchChains(in: indexer)
        Self.expectSessionMatchesNoSessionTwice(in: indexer, classNames: classNames)
        await Self.expectConcurrentResolutionMatchesSequential(in: indexer, classNames: classNames)
    }

    /// The filter the image-mode comparisons stand on keeps most classes and
    /// drops the Swift ones.
    @Test("The classes compared across readings in image mode are most of the image's", arguments: frameworkNames)
    func classesReadingAlikeAreMostClasses(frameworkName: String) async throws {
        let (indexer, machO) = try await PreparedIndexers.indexer(forFrameworkNamed: frameworkName)
        let classNamesReadingAlike = Self.classNamesReadingAlike(in: indexer, machO: machO)
        #expect(classNamesReadingAlike.count * 2 > indexer.classNames.count, "\(classNamesReadingAlike.count) of \(indexer.classNames.count)")
        let swiftClassNames = indexer.classNames.filter { indexer.classRecord(forName: $0)?.isSwiftStable == true }
        #expect(swiftClassNames.allSatisfy { !classNamesReadingAlike.contains($0) })
    }

    @Test("Nothing is found under a name the image does not have")
    func unknownNamesFindNothing() async throws {
        let (indexer, _) = try await PreparedIndexers.indexer(forFrameworkNamed: "Foundation")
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
        let (indexer, _) = try await PreparedIndexers.indexer(forFrameworkNamed: frameworkName)
        Self.expectSuperclassNamesMatchChains(in: indexer)
    }

    // MARK: - Sessions

    /// One session for the whole image, as a corpus build uses it, read
    /// twice: the first pass fills it, the second reads from it.
    @Test("A session gives the same results as none, and keeps superclasses", arguments: frameworkNames)
    func sessionMatchesNoSession(frameworkName: String) async throws {
        let (indexer, machO) = try await PreparedIndexers.indexer(forFrameworkNamed: frameworkName)
        Self.expectSessionMatchesNoSessionTwice(in: indexer, classNames: Self.classNamesReadingAlike(in: indexer, machO: machO))
    }

    /// The session keeps a class's superclasses, not the class itself.
    @Test("A session keeps the superclasses, not the class asked for")
    func sessionKeepsOnlySuperclasses() async throws {
        let (indexer, _) = try await PreparedIndexers.indexer(forFrameworkNamed: "Foundation")
        let session = ObjCResolutionSession()
        let chain = try #require(indexer.classInfoChain(forName: "NSMutableString", in: session))
        #expect(chain.first?.name == "NSMutableString")
        #expect(session.cachedValueCount == chain.count - 1)
    }

    /// A session released after a batch frees what it kept.
    @Test("A session goes when the caller lets it go")
    func sessionIsReleased() async throws {
        let (indexer, _) = try await PreparedIndexers.indexer(forFrameworkNamed: "Foundation")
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
    /// sharing one session, against the same parsed one at a time without
    /// one. Run under `--sanitize=thread` as well.
    @Test("Parsing from many tasks at once, sharing a session, equals parsing one at a time", arguments: frameworkNames)
    func concurrentResolutionMatchesSequential(frameworkName: String) async throws {
        let (indexer, machO) = try await PreparedIndexers.indexer(forFrameworkNamed: frameworkName)
        await Self.expectConcurrentResolutionMatchesSequential(in: indexer, classNames: Self.classNamesReadingAlike(in: indexer, machO: machO))
    }

    private static func expectConcurrentResolutionMatchesSequential<MachO: ObjCMetadataSource>(
        in indexer: ObjCInterfaceIndexer<MachO>,
        classNames classNamesToCompare: Set<String>
    ) async {
        let classNames = indexer.classNames.filter(classNamesToCompare.contains)
        let protocolNames = indexer.protocolNames
        let categoryNames = indexer.categoryNames
        let expected = SequentialResults(of: indexer, classNames: classNames)
        let session = ObjCResolutionSession()

        let mismatchingNames = await withTaskGroup(of: String?.self) { group in
            for name in classNames {
                group.addTask {
                    indexer.classInfoChain(forName: name, in: session) == expected.classInfoChains[name] ? nil : name
                }
            }
            for name in protocolNames {
                group.addTask {
                    indexer.protocolInfo(forName: name, in: session) == expected.protocolInfos[name] ? nil : name
                }
            }
            for name in categoryNames {
                group.addTask {
                    indexer.categoryInfo(forName: name, in: session) == expected.categoryInfos[name] ? nil : name
                }
            }
            for name in classNames {
                group.addTask {
                    indexer.superclassNames(ofClassNamed: name) == expected.classInfoChains[name]?.map(\.name) ? nil : name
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
    @Test("A supplied class's chain is its own information, then its superclasses' found by name")
    func suppliedClassInfoChainsFollowNames() async throws {
        let (plainIndexer, machO) = try await PreparedIndexers.indexer(forFrameworkNamed: "Foundation")

        // Read again below, so a chain the runtime cannot lay out in between.
        let classNamesReadingAlike = Self.classNamesReadingAlike(in: plainIndexer, machO: machO)
        let sourceCandidate = plainIndexer.classNames.sorted().lazy.compactMap { className -> (ObjCClass64, ObjCClassInfo, String)? in
            guard classNamesReadingAlike.contains(className),
                  let record = plainIndexer.classRecord(forName: className),
                  let objcClass = record.objcClass as? ObjCClass64,
                  let info = plainIndexer.classInfoChain(forName: className)?.first,
                  !info.protocols.isEmpty, !info.ivars.isEmpty, !info.methods.isEmpty,
                  let superClassName = info.superClassName,
                  plainIndexer.classRecord(forName: superClassName) != nil
            else { return nil }
            return (objcClass, info, superClassName)
        }.first
        let (sourceClass, sourceInfo, sourceSuperclassName) = try #require(sourceCandidate)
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

        // Each stand-in's own information is the source class's under its
        // name, read from the `class_ro_t` as the metadata source reads it.
        var ownInfoByName: [String: ObjCClassInfo] = [:]
        for suppliedClass in suppliedClasses {
            let readInfo = try #require(machO.objcClassInfo(
                readOnlyDataOffset: suppliedClass.readOnlyDataOffset,
                metaclassReadOnlyDataOffset: suppliedClass.metaclassReadOnlyDataOffset,
                name: suppliedClass.name,
                superClassName: suppliedClass.superClassName
            )?.info)
            #expect(readInfo.methods == sourceInfo.methods)
            ownInfoByName[suppliedClass.name] = readInfo
        }
        let listedSuperclassChain = try #require(indexer.classInfoChain(forName: sourceSuperclassName))
        func ownInfo(_ name: String) -> ObjCClassInfo { ownInfoByName[name]! }
        let expectedChains: [String: [ObjCClassInfo]] = [
            "SuppliedStandIn": [ownInfo("SuppliedStandIn")] + listedSuperclassChain,
            "SuppliedStandInSubclass": [ownInfo("SuppliedStandInSubclass"), ownInfo("SuppliedStandIn")] + listedSuperclassChain,
            "SuppliedCycleFirst": [ownInfo("SuppliedCycleFirst"), ownInfo("SuppliedCycleSecond")],
            "SuppliedCycleSecond": [ownInfo("SuppliedCycleSecond"), ownInfo("SuppliedCycleFirst")],
            "SuppliedOrphan": [ownInfo("SuppliedOrphan")],
        ]

        let session = ObjCResolutionSession()
        for suppliedClass in suppliedClasses {
            let name = suppliedClass.name
            let expectedChain = try #require(expectedChains[name])
            let record = try #require(indexer.suppliedClassRecord(forName: name))
            #expect(indexer.suppliedClassInfoChain(forName: name) == expectedChain, "\(name)")
            #expect(indexer.suppliedClassInfoChain(forName: name, in: session) == expectedChain, "\(name)")
            #expect(indexer.superclassNames(ofClassNamed: name) == expectedChain.map(\.name), "\(name)")
            #expect(record.suppliedClass == suppliedClass)
            #expect(record.superclassName == expectedChain.first?.superClassName)
            #expect(record.adoptedProtocolNames == expectedChain.first?.protocols.map(\.name))
            #expect(record.ivarNamesWithUnknownOffset.isEmpty)
            #expect(indexer.classRecord(forName: name) == nil)
            #expect(indexer.classInfoChain(forName: name) == nil)
        }
        // Read again from the session, the supplied superclass and the
        // listed chain included.
        for suppliedClass in suppliedClasses {
            #expect(indexer.suppliedClassInfoChain(forName: suppliedClass.name, in: session) == expectedChains[suppliedClass.name])
        }
        #expect(session.cachedValueCount > 0)
    }

    // MARK: - Allocation

    /// Every member array of every parsed info — the protocols' expanded
    /// down the protocol tree — has the capacity a fresh array of its
    /// elements has.
    @Test("Parsed member arrays are allocated for their elements", arguments: frameworkNames)
    func parsedArraysHoldNoSlack(frameworkName: String) async throws {
        let (indexer, _) = try await PreparedIndexers.indexer(forFrameworkNamed: frameworkName)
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

    /// Each class's chain against its record and the metadata source read
    /// directly: the first element is the class object parsed, the names are
    /// those the superclass pointers give, and when the superclass is a class
    /// of this image the rest of the chain is that class's own chain.
    ///
    /// The parsed information is compared with a second reading only for the
    /// classes in `comparedClassNames`; the names and the record's fields,
    /// which no runtime rewrites, for every class.
    private static func expectClassInfoChainsFollowRecords<MachO: ObjCMetadataSource>(
        in indexer: ObjCInterfaceIndexer<MachO>,
        machO: MachO,
        comparingParsedInfoOf comparedClassNames: Set<String>
    ) {
        var comparedCount = 0
        var parsedInfoComparedCount = 0
        var mismatchingNames: [String] = []
        for name in indexer.classNames {
            guard let record = indexer.classRecord(forName: name) else { continue }
            comparedCount += 1
            guard let chain = indexer.classInfoChain(forName: name),
                  let ownInfo = chain.first,
                  record.name == name,
                  ownInfo.name == name,
                  record.superclassName == ownInfo.superClassName,
                  record.adoptedProtocolNames == ownInfo.protocols.map(\.name),
                  record.isSwiftStable == record.objcClass.isSwiftStable,
                  chain.map(\.name) == indexer.superclassNames(ofClassNamed: name)
            else {
                mismatchingNames.append(name)
                continue
            }
            guard comparedClassNames.contains(name) else { continue }
            parsedInfoComparedCount += 1
            if ownInfo != machO.objcClassInfo(of: record.objcClass) {
                mismatchingNames.append(name)
                continue
            }
            if let superclassName = ownInfo.superClassName,
               indexer.classRecord(forName: superclassName) != nil,
               chain.count > 1, chain[1].name == superclassName,
               Array(chain.dropFirst()) != indexer.classInfoChain(forName: superclassName) {
                mismatchingNames.append(name)
            }
        }
        #expect(comparedCount > 0)
        #expect(parsedInfoComparedCount > 0)
        #expect(mismatchingNames.isEmpty, "\(mismatchingNames.count) of \(comparedCount) chains differ: \(mismatchingNames.prefix(10))")
    }

    private static func expectProtocolAndCategoryInfosFollowRecords<MachO: ObjCMetadataSource>(
        in indexer: ObjCInterfaceIndexer<MachO>,
        machO: MachO
    ) {
        var mismatchingNames: [String] = []
        let protocolNames = indexer.protocolNames
        for name in protocolNames {
            guard let record = indexer.protocolRecord(forName: name),
                  let protocolInfo = indexer.protocolInfo(forName: name),
                  protocolInfo == machO.objcProtocolInfo(of: record.objcProtocol),
                  record.name == name,
                  protocolInfo.name == name,
                  record.adoptedProtocolNames == protocolInfo.protocols.map(\.name)
            else {
                mismatchingNames.append(name)
                continue
            }
        }
        let categoryNames = indexer.categoryNames
        for name in categoryNames {
            guard let record = indexer.categoryRecord(forName: name),
                  let categoryInfo = indexer.categoryInfo(forName: name),
                  categoryInfo == machO.objcCategoryInfo(of: record.objcCategory),
                  record.uniqueName == name,
                  categoryInfo.uniqueName == name,
                  record.className == categoryInfo.className,
                  record.adoptedProtocolNames == categoryInfo.protocols.map(\.name),
                  !record.isAttributedToSuppliedClass
            else {
                mismatchingNames.append(name)
                continue
            }
        }
        #expect(!protocolNames.isEmpty)
        #expect(!categoryNames.isEmpty)
        #expect(mismatchingNames.isEmpty, "\(mismatchingNames.count) of \(protocolNames.count + categoryNames.count) differ: \(mismatchingNames.prefix(10))")
    }

    /// `expectSessionMatchesNoSession(in:classNames:session:)` twice over one
    /// session: the second pass reads what the first kept, and keeps nothing
    /// more.
    private static func expectSessionMatchesNoSessionTwice<MachO: ObjCMetadataSource>(
        in indexer: ObjCInterfaceIndexer<MachO>,
        classNames: Set<String>
    ) {
        #expect(!classNames.isEmpty)
        let session = ObjCResolutionSession()

        Self.expectSessionMatchesNoSession(in: indexer, classNames: classNames, session: session)
        let cachedValueCount = session.cachedValueCount
        #expect(cachedValueCount > 0)

        Self.expectSessionMatchesNoSession(in: indexer, classNames: classNames, session: session)
        #expect(session.cachedValueCount == cachedValueCount)
    }

    /// Every protocol and category, and the classes in `classNames`, parsed
    /// through `session` against the same parsed without one.
    private static func expectSessionMatchesNoSession<MachO: ObjCMetadataSource>(
        in indexer: ObjCInterfaceIndexer<MachO>,
        classNames: Set<String>,
        session: ObjCResolutionSession
    ) {
        var mismatchingNames: [String] = []
        for name in indexer.classNames where classNames.contains(name) && indexer.classInfoChain(forName: name, in: session) != indexer.classInfoChain(forName: name) {
            mismatchingNames.append(name)
        }
        for name in indexer.protocolNames where indexer.protocolInfo(forName: name, in: session) != indexer.protocolInfo(forName: name) {
            mismatchingNames.append(name)
        }
        for name in indexer.categoryNames where indexer.categoryInfo(forName: name, in: session) != indexer.categoryInfo(forName: name) {
            mismatchingNames.append(name)
        }
        #expect(mismatchingNames.isEmpty, "\(mismatchingNames.count) differ: \(mismatchingNames.prefix(10))")
    }

    private static func expectSuperclassNamesMatchChains<MachO: ObjCMetadataSource>(in indexer: ObjCInterfaceIndexer<MachO>) {
        var comparedCount = 0
        var mismatchingNames: [String] = []
        for name in indexer.classNames {
            guard let chain = indexer.classInfoChain(forName: name) else { continue }
            comparedCount += 1
            if indexer.superclassNames(ofClassNamed: name) != chain.map(\.name) {
                mismatchingNames.append(name)
            }
        }
        #expect(comparedCount > 0)
        #expect(mismatchingNames.isEmpty, "\(mismatchingNames.count) of \(comparedCount) differ: \(mismatchingNames.prefix(10))")
    }

    // MARK: - Classes Reading Alike

    /// The classes of an image mapped into this process that read the same
    /// whenever they are read: those with no Swift class along their chain.
    ///
    /// When the Swift runtime first initializes a Swift class whose layout
    /// it settles at run time, it rewrites the class's `class_ro_t` in place
    /// — the instance size and the ivar offsets — and any test in this
    /// process can do that at any moment, for instance by first using
    /// `JSONEncoder`. The Objective-C runtime never writes a mapped
    /// `class_ro_t` — it copies one before changing it — and the frameworks
    /// read here come from the dyld shared cache with their ivars already
    /// laid out. So a chain without a Swift class reads alike across
    /// readings, while one with a Swift class is compared in file mode only.
    static func classNamesReadingAlike(in indexer: ObjCInterfaceIndexer<MachOImage>, machO: MachOImage) -> Set<String> {
        Set(indexer.classNames.filter { name in
            guard let record = indexer.classRecord(forName: name) else { return false }
            return chainHoldsNoSwiftClass(from: record.objcClass, in: machO)
        })
    }

    /// Whether neither `objcClass` nor any superclass it reaches through
    /// ``ObjCMetadataSource/objcSuperClass(of:)`` is a Swift class.
    private static func chainHoldsNoSwiftClass<Class: ObjCClassProtocol>(from objcClass: Class, in machO: MachOImage) -> Bool {
        var visitedClassCount = 0
        var machOAndClass: (MachOImage, Class)? = (machO, objcClass)
        while let (currentMachO, currentClass) = machOAndClass {
            guard !currentClass.isSwift else { return false }
            visitedClassCount += 1
            // No real chain is this long; a damaged one could loop.
            guard visitedClassCount < 256 else { return false }
            machOAndClass = currentMachO.objcSuperClass(of: currentClass)
        }
        return true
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

/// One prepared indexer per framework, mapped or read from the file, for the
/// whole suite: preparing AppKit takes seconds, and every test only reads.
private enum PreparedIndexers {
    private static let lock = NSLock()

    nonisolated(unsafe) private static var preparations: [String: Task<(ObjCInterfaceIndexer<MachOImage>, MachOImage), any Error>] = [:]

    nonisolated(unsafe) private static var filePreparations: [String: Task<(ObjCInterfaceIndexer<MachOFile>, MachOFile), any Error>] = [:]

    /// The framework mapped into this process.
    static func indexer(forFrameworkNamed frameworkName: String) async throws -> (indexer: ObjCInterfaceIndexer<MachOImage>, machO: MachOImage) {
        try await preparation(forFrameworkNamed: frameworkName).value
    }

    /// The framework read from the dyld shared cache on disk.
    static func fileIndexer(forFrameworkNamed frameworkName: String) async throws -> (indexer: ObjCInterfaceIndexer<MachOFile>, machO: MachOFile) {
        try await filePreparation(forFrameworkNamed: frameworkName).value
    }

    private static func filePreparation(forFrameworkNamed frameworkName: String) -> Task<(ObjCInterfaceIndexer<MachOFile>, MachOFile), any Error> {
        lock.lock()
        defer { lock.unlock() }
        if let preparation = filePreparations[frameworkName] {
            return preparation
        }
        let preparation = Task {
            let cacheURL = try #require(DyldCache.host?.url)
            let machO = try #require(try DyldCache(url: cacheURL).machOFile(by: .name(frameworkName)), "no \(frameworkName) in the dyld cache file")
            let indexer = ObjCInterfaceIndexer(machO: machO, imagePath: machO.imagePath)
            try await indexer.prepare()
            return (indexer, machO)
        }
        filePreparations[frameworkName] = preparation
        return preparation
    }

    private static func preparation(forFrameworkNamed frameworkName: String) -> Task<(ObjCInterfaceIndexer<MachOImage>, MachOImage), any Error> {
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
            return (indexer, machO)
        }
        preparations[frameworkName] = preparation
        return preparation
    }
}

// MARK: - Sequential Results

/// The chains of the classes named, and every protocol and category of an
/// indexer, parsed one at a time without a session: the reference the
/// concurrent parsing is held to.
private struct SequentialResults: Sendable {
    let classInfoChains: [String: [ObjCClassInfo]]

    let protocolInfos: [String: ObjCProtocolInfo]

    let categoryInfos: [String: ObjCCategoryInfo]

    init<MachO: ObjCMetadataSource>(of indexer: ObjCInterfaceIndexer<MachO>, classNames: [String]) {
        var classInfoChains: [String: [ObjCClassInfo]] = [:]
        for name in classNames {
            classInfoChains[name] = indexer.classInfoChain(forName: name)
        }
        var protocolInfos: [String: ObjCProtocolInfo] = [:]
        for name in indexer.protocolNames {
            protocolInfos[name] = indexer.protocolInfo(forName: name)
        }
        var categoryInfos: [String: ObjCCategoryInfo] = [:]
        for name in indexer.categoryNames {
            categoryInfos[name] = indexer.categoryInfo(forName: name)
        }
        self.classInfoChains = classInfoChains
        self.protocolInfos = protocolInfos
        self.categoryInfos = categoryInfos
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
