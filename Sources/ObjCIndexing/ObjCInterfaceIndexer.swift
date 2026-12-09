import Foundation
import MachOKit
import MachOObjCSection
import ObjCDeclarationRendering
import ObjCDump
import ObjCMetadataSource
import ObjCTypeDecodeKit
import Semantic
import SwiftStdlibToolbox

/// Per-image Objective-C interface index: the parsed data store for one
/// Mach-O binary's classes, protocols, categories and C struct/union
/// definitions.
///
/// Construct it with a Mach-O, call ``prepare()`` once, then query. Callers
/// deal only in names, the records the index keeps and the info types.
///
/// ## Records and on-demand parsing
///
/// What the index keeps of each class, protocol and category is a record —
/// ``ObjCClassRecord``, ``ObjCProtocolRecord``, ``ObjCCategoryRecord``,
/// ``ObjCSuppliedClassRecord``: its name, the record it is read from, its
/// superclass's and its protocols' names. The members are parsed when they
/// are asked for, by ``classInfoChain(forName:in:)`` and its siblings, along
/// the same path and with the same options `prepare()` reads them with, so
/// they come out equal to what it read. A caller printing many declarations
/// in a row passes one ``ObjCResolutionSession`` to every call, which keeps
/// the superclasses and protocols it parsed until it is released.
///
/// ## File mode and image mode
///
/// `MachO` is either a `MachOFile` — a binary read off disk, of any
/// architecture or platform, inside a dyld shared cache or standalone — or a
/// `MachOImage`, an image already mapped into this process. The parameter is
/// inferred from the `machO` argument at `init`, so call sites written before
/// this type was generic keep compiling unchanged.
///
/// The two modes are not perfectly interchangeable, and the difference shows
/// up in superclass chains: file mode can only follow a superclass into
/// another binary of the same dyld shared cache, so for a standalone file the
/// chain stops at the first superclass defined elsewhere. See
/// ``ObjCMetadataSource/objcSuperClass(of:)``.
///
/// ## Classes without a class object
///
/// The walk finds classes through the image's class lists, and three kinds of
/// Swift class with an Objective-C ancestor are not on them: generic classes,
/// and the classes registered through `__objc_stublist`. A host that reads
/// Swift metadata passes them in as ``ObjCSuppliedClass`` values at `init`;
/// they are indexed after the listed classes and appear in ``classNames``, but
/// are looked up through ``suppliedClassGroup(forName:)`` rather than
/// ``classGroup(forName:)``, since no class object stands behind them.
///
/// ## Export verdicts
///
/// `prepare()` also reads, for every listed class, whether an exported symbol
/// publishes its class object (``exportStatus(ofClassNamed:)``), so a host can
/// mark a whole class list without printing anything, and
/// `ObjCInterfaceBuilder` filters by the same verdicts. The cost is one pass
/// over the export trie and a set lookup per class.
///
/// This index answers "what is in this binary". It deliberately does not
/// answer "what subclasses what" — inheritance and protocol adoption are
/// broadcast through ``ObjCIndexingEvent`` as the walk discovers them, and
/// accumulating them is the caller's business. Building those reverse tables
/// eagerly costs time and memory proportional to the binary's class and
/// category count, which every caller paid whether or not it wanted them.
///
/// `@unchecked Sendable`: the stored `ObjCDump` / `MachOObjCSection` values are
/// not themselves `Sendable`, but `machO` is an immutable `let` and every
/// dictionary is mutex-guarded and immutable once `prepare()` returns. The
/// on-demand parsing reads `machO` and the records and writes nothing of the
/// indexer's, so any number of tasks can parse at once; what they share is
/// the session they are given, which locks for itself.
public final class ObjCInterfaceIndexer<MachO: ObjCMetadataSource>: @unchecked Sendable {

    // MARK: - Group Types

    /// A class paired with its own `ObjCClassInfo` plus the `ObjCClassInfo`
    /// of every superclass (resolved across images), `info.first` being the
    /// class itself.
    public typealias ObjCClassGroup = (objcClass: any ObjCClassProtocol, info: [ObjCClassInfo])

    public typealias ObjCProtocolGroup = (objcProtocol: any ObjCProtocolProtocol, info: ObjCProtocolInfo)

    public typealias ObjCCategoryGroup = (objcCategory: any ObjCCategoryProtocol, info: ObjCCategoryInfo)

    // MARK: - C Struct / Union

    /// A C `struct` / `union` definition harvested from the ivar / method /
    /// property type encodings of the image's ObjC metadata.
    private struct CStructOrUnion: Hashable {
        let name: String

        let fields: [ObjCField]

        var hasBitFieldOnly: Bool {
            fields.allSatisfy { $0.bitWidth != nil }
        }

        var numberOfHasNameFields: Int {
            fields.count { $0.name != nil }
        }

        @SemanticStringBuilder
        func semanticString(isStruct: Bool, context: ObjCRenderingContext<MachO>) -> SemanticString {
            Keyword(isStruct ? "struct" : "union")
            Space()
            TypeName(kind: .other, name)
            Joined {
                MemberList(level: 1) {
                    for (index, field) in fields.enumerated() {
                        field.semanticString(fallbackName: "x\(index)", level: 1, context: context)
                    }
                }
            } prefix: {
                " {"
            } suffix: {
                Indent(level: 0)
                "}"
            }
        }
    }

    // MARK: - Indexed Image

    /// The Mach-O this indexer parses. Bound at `init` and never
    /// reassigned; `prepare()` reads it to populate the data store below.
    private let machO: MachO

    /// The image path recorded into every emitted event. Passed
    /// explicitly rather than derived from `machO.imagePath`: an indexer may
    /// be constructed from a path that differs from the resolved image own
    /// path — e.g. in Debug builds a main-executable stub path resolves to a
    /// sibling `.debug.dylib` image whose `imagePath` is not the stub one.
    private let imagePath: String

    // MARK: - Interface Data Store

    // `@Mutex` (FrameworkToolbox) expands each store below into an
    // `os_unfair_lock`-backed box named `_classes` and so on, plus get / set /
    // `_modify` accessors. `_modify` is why the macro is used rather than a
    // hand-written box: it makes `classes[name] = group` one read-modify-write
    // under a single lock acquisition, where a get/set-only property would
    // release the lock in between.
    //
    // That lock is not reentrant, so a `_modify` on one of these must not
    // reach back into the same property — every access here is a plain
    // read or write of one key.

    @Mutex
    private var classes: [String: ObjCClassGroup] = [:]

    @Mutex
    private var suppliedClassGroups: [String: ObjCSuppliedClassGroup] = [:]

    @Mutex
    private var protocols: [String: ObjCProtocolGroup] = [:]

    @Mutex
    private var categories: [String: ObjCCategoryGroup] = [:]

    @Mutex
    private var structs: [String: CStructOrUnion] = [:]

    @Mutex
    private var unions: [String: CStructOrUnion] = [:]

    @Mutex
    private var classExportStatuses: [String: ObjCExportStatus] = [:]

    @Mutex
    private var classRecords: [String: ObjCClassRecord] = [:]

    @Mutex
    private var suppliedClassRecords: [String: ObjCSuppliedClassRecord] = [:]

    @Mutex
    private var protocolRecords: [String: ObjCProtocolRecord] = [:]

    @Mutex
    private var categoryRecords: [String: ObjCCategoryRecord] = [:]

    @Mutex
    private var storedExportIndex: ObjCExportIndex?

    private let suppliedClasses: [ObjCSuppliedClass]

    private let eventHandler: (@Sendable (ObjCIndexingEvent) -> Void)?

    /// Creates an indexer over `machO`, recording `imagePath` into every event
    /// it emits.
    ///
    /// - Parameters:
    ///   - machO: The Mach-O to parse — a file on disk or a loaded image. Read
    ///     during ``prepare()``, and again by the on-demand parsing
    ///     (``classInfoChain(forName:in:)`` and its siblings), so it has to stay
    ///     readable for as long as the indexer is queried.
    ///   - imagePath: The path recorded into emitted events. Passed explicitly
    ///     rather than derived from the image, because the two can legitimately
    ///     differ — see the `imagePath` stored property.
    ///   - suppliedClasses: Classes the image keeps no class object for, as a
    ///     host that reads Swift metadata found them. Each is read from its
    ///     `class_ro_t` and indexed after the classes of the class lists, in
    ///     the order given. One is skipped, with nothing reported, when its
    ///     name is empty or already taken — by a class object, or by a
    ///     supplied class earlier in the array — or when no `class_ro_t` can be
    ///     read at its offset; ``suppliedClassGroup(forName:)`` then returns
    ///     `nil` for it.
    ///   - eventHandler: Receives progress and relationship events during
    ///     ``prepare()``.
    ///
    ///     **Relationship data is delivered only through this handler.** An
    ///     indexer built without one keeps no record of inheritance or protocol
    ///     adoption in any form — that is this library's boundary, not a
    ///     degraded mode. A caller that needs relationships must install the
    ///     handler here, at construction; there is no way to attach one after
    ///     ``prepare()`` and recover what was discovered. Passing `nil` while
    ///     expecting relationship data fails silently: the code compiles, the
    ///     walk runs, and the relationships are simply gone.
    ///
    ///     The handler must tolerate being called from any execution context.
    ///     Today the walk is single-threaded and the handler runs synchronously
    ///     on `prepare()`'s own context, but that is the current implementation
    ///     rather than a promise — the parameter is `@Sendable` precisely so the
    ///     walk can be parallelised later. Synchronise your own state; do not
    ///     drop a lock because today's walk happens not to need it.
    public init(
        machO: MachO,
        imagePath: String,
        suppliedClasses: [ObjCSuppliedClass] = [],
        eventHandler: (@Sendable (ObjCIndexingEvent) -> Void)? = nil
    ) {
        self.machO = machO
        self.imagePath = imagePath
        self.suppliedClasses = suppliedClasses
        self.eventHandler = eventHandler
    }

    // MARK: - Preparation

    /// Parse this indexer's Mach-O image (`machO`, bound at `init`) into the
    /// data store: every class / protocol / category, the C struct / union
    /// definitions harvested from their type encodings, and the export
    /// verdicts of the listed classes.
    ///
    /// Call once after construction, after which the store is immutable.
    ///
    /// Progress and relationship events are delivered to the `eventHandler`
    /// supplied at `init`, as the walk discovers them. Three properties of
    /// that stream are worth relying on — and one is worth not relying on:
    ///
    /// - **Emission order is deterministic.** For one image and one version of
    ///   this library, two runs emit exactly the same sequence. Every
    ///   class-phase event precedes every category-phase event; within the
    ///   class phase classes follow the `__objc_classlist` walk, then the
    ///   supplied classes in the order given, each emitting its
    ///   `subclassIndexed` before its `conformanceIndexed` events in
    ///   declaration order; the category phase walks its list the same way.
    ///   Accumulating the stream in arrival order therefore reproduces the
    ///   binary's declaration order, which is what this library's own reverse
    ///   tables used to guarantee. Changing this order is a breaking change.
    ///
    /// - **There is no idempotence guard.** Calling this twice walks the image
    ///   twice and replays the whole event stream. The parsed store is
    ///   overwritten wholesale so it survives that, but a consumer accumulating
    ///   events will see every relationship a second time. Deduplicate, or
    ///   call this once per indexer.
    ///
    /// - **Relationship data only exists while this runs.** Nothing is retained
    ///   afterwards, so a consumer's tables are being filled *during* this
    ///   call, not sitting ready before it. Queries against them belong after
    ///   this returns.
    ///
    /// - **The handler's execution context is not promised.** See the
    ///   `eventHandler` parameter of ``init(machO:imagePath:suppliedClasses:eventHandler:)``.
    public func prepare() async throws {
        var classByName: [String: ObjCClassGroup] = [:]
        var protocolByName: [String: ObjCProtocolGroup] = [:]
        var categoryByName: [String: ObjCCategoryGroup] = [:]
        var structsByName: [String: CStructOrUnion] = [:]
        var unionsByName: [String: CStructOrUnion] = [:]
        var classInfoCache: [String: ObjCClassInfo] = [:]
        var classExportStatusByName: [String: ObjCExportStatus] = [:]
        var classRecordByName: [String: ObjCClassRecord] = [:]
        var suppliedClassRecordByName: [String: ObjCSuppliedClassRecord] = [:]
        var protocolRecordByName: [String: ObjCProtocolRecord] = [:]
        var categoryRecordByName: [String: ObjCCategoryRecord] = [:]

        // One pass over the export trie, then a set lookup per class.
        let exportIndex = ObjCExportIndex(machO: machO)

        func setObjCType(_ type: ObjCType) {
            switch type {
            case .struct(let name, let fields):
                if let name {
                    let newStruct = CStructOrUnion(name: name, fields: fields ?? [])
                    guard !newStruct.hasBitFieldOnly else { return }
                    if let existStruct = structsByName[name] {
                        if existStruct.numberOfHasNameFields < newStruct.numberOfHasNameFields {
                            structsByName[name] = newStruct
                        }
                    } else {
                        structsByName[name] = newStruct
                    }
                }
            case .union(let name, let fields):
                if let name {
                    let newUnion = CStructOrUnion(name: name, fields: fields ?? [])
                    guard !newUnion.hasBitFieldOnly else { return }
                    if let existUnion = unionsByName[name] {
                        if existUnion.numberOfHasNameFields < newUnion.numberOfHasNameFields {
                            unionsByName[name] = newUnion
                        }
                    } else {
                        unionsByName[name] = newUnion
                    }
                }
            default:
                break
            }
        }

        func setObjCTypeFromMethods(_ methods: [ObjCMethodInfo]) {
            for method in methods {
                if let returnType = method.returnType {
                    setObjCType(returnType)
                }

                if let argumentInfos = method.argumentInfos {
                    for argumentInfo in argumentInfos {
                        setObjCType(argumentInfo.type)
                    }
                }
            }
        }

        func setObjCTypeFromProperties(_ properties: [ObjCPropertyInfo]) {
            for property in properties {
                for attribute in property.attributes {
                    if let type = attribute.type {
                        setObjCType(type)
                    }
                }
            }
        }

        // Clang lists a class that implements `+load` in `__objc_nlclslist`
        // and in `__objc_classlist` as well, so the two overlap: each class
        // record is taken once, where it first appears. Walked twice, such a
        // class reported its relationships twice, and the progress count,
        // deduplicated by name, never reached its total.
        var seenClassOffsets: Set<Int> = []
        let objcClasses: [any ObjCClassProtocol] = (
            machO.objc.classes64.orEmpty + machO.objc.classes32.orEmpty
                + machO.objc.nonLazyClasses64.orEmpty + machO.objc.nonLazyClasses32.orEmpty
        ).filter { seenClassOffsets.insert($0.offset).inserted }

        // A supplied class whose name is empty or repeats an earlier one's
        // is skipped before the count is taken; one whose name a class object
        // took, or whose `class_ro_t` cannot be read, only when it comes up.
        var seenSuppliedClassNames: Set<String> = []
        let candidateSuppliedClasses = suppliedClasses.filter {
            !$0.name.isEmpty && seenSuppliedClassNames.insert($0.name).inserted
        }
        let classCount = objcClasses.count + candidateSuppliedClasses.count

        // One-shot progress marker so the loading indicator can surface
        // "Indexing Objective-C subclasses…" before the per-class loop
        // starts pushing `.loadingObjCClasses` updates. Inheritance and
        // protocol-adoption events are emitted inline below — every class in
        // `__objc_classlist` (including Swift-derived ones via the same
        // record format) is reported as we walk the list, and every supplied
        // class after them.
        eventHandler?(ObjCIndexingEvent.progress(
            phase: .indexingSubclasses,
            itemDescription: "",
            currentCount: 0,
            totalCount: classCount
        ))

        for objcClass in objcClasses {
            let objcClassGroup: ObjCClassGroup = (objcClass, infoWithSuperclasses(class: objcClass, in: machO, cache: &classInfoCache))
            guard let objcClassInfo = objcClassGroup.info.first else { continue }
            classByName[objcClassInfo.name] = objcClassGroup
            classRecordByName[objcClassInfo.name] = ObjCClassRecord(
                name: objcClassInfo.name,
                objcClass: objcClass,
                superclassName: objcClassInfo.superClassName,
                adoptedProtocolNames: objcClassInfo.protocols.map(\.name),
                isSwiftStable: objcClass.isSwiftStable
            )
            classExportStatusByName[objcClassInfo.name] = exportIndex.exportStatus(ofClassObjectAt: objcClass.offset)
            eventHandler?(ObjCIndexingEvent.progress(
                phase: .loadingClasses,
                itemDescription: objcClassInfo.name,
                currentCount: classByName.count,
                totalCount: classCount
            ))

            // Report the relationships this record carries. The class info is
            // already extracted — `superClassName` was resolved through
            // MachO's bind/rebase walking by `infoWithSuperclasses`, so we
            // don't redo that work here. `isSwiftStable` comes off the raw
            // class_t record itself, so consumers can label bridged classes as
            // Swift without any string-name bridging.
            //
            // Superclass first, then adopted protocols in declaration order:
            // consumers accumulating in arrival order depend on this, see
            // `prepare()`'s ordering guarantee.
            if let superClassName = objcClassInfo.superClassName, !superClassName.isEmpty {
                eventHandler?(
                    ObjCIndexingEvent.subclassIndexed(
                        className: objcClassInfo.name,
                        superclass: superClassName,
                        imagePath: imagePath,
                        isSwiftStable: objcClass.isSwiftStable
                    )
                )
            }

            for adoptedProtocol in objcClassInfo.protocols {
                eventHandler?(
                    ObjCIndexingEvent.conformanceIndexed(
                        className: objcClassInfo.name,
                        protocolName: adoptedProtocol.name,
                        imagePath: imagePath,
                        isSwiftStable: objcClass.isSwiftStable
                    )
                )
            }

            for ivar in objcClassInfo.ivars {
                if let type = ivar.type {
                    setObjCType(type)
                }
            }

            setObjCTypeFromProperties(objcClassInfo.properties + objcClassInfo.classProperties)
            setObjCTypeFromMethods(objcClassInfo.methods + objcClassInfo.classMethods)
        }

        // The supplied classes, read from their `class_ro_t` and reported the
        // way the listed classes are. All three kinds are Swift classes of the
        // stable ABI.
        var suppliedClassReadings: [(suppliedClass: ObjCSuppliedClass, info: ObjCClassInfo, ivarNamesWithUnknownOffset: Set<String>)] = []
        var suppliedClassInfoByName: [String: (suppliedClass: ObjCSuppliedClass, info: ObjCClassInfo)] = [:]

        for suppliedClass in candidateSuppliedClasses {
            guard classByName[suppliedClass.name] == nil,
                  let (suppliedClassInfo, ivarNamesWithUnknownOffset) = machO.objcClassInfo(
                      readOnlyDataOffset: suppliedClass.readOnlyDataOffset,
                      metaclassReadOnlyDataOffset: suppliedClass.metaclassReadOnlyDataOffset,
                      name: suppliedClass.name,
                      superClassName: suppliedClass.superClassName
                  )
            else { continue }
            suppliedClassReadings.append((suppliedClass, suppliedClassInfo, ivarNamesWithUnknownOffset))
            suppliedClassInfoByName[suppliedClass.name] = (suppliedClass, suppliedClassInfo)
            eventHandler?(ObjCIndexingEvent.progress(
                phase: .loadingClasses,
                itemDescription: suppliedClassInfo.name,
                currentCount: classByName.count + suppliedClassInfoByName.count,
                totalCount: classCount
            ))

            if let superClassName = suppliedClassInfo.superClassName, !superClassName.isEmpty {
                eventHandler?(
                    ObjCIndexingEvent.subclassIndexed(
                        className: suppliedClassInfo.name,
                        superclass: superClassName,
                        imagePath: imagePath,
                        isSwiftStable: true
                    )
                )
            }

            for adoptedProtocol in suppliedClassInfo.protocols {
                eventHandler?(
                    ObjCIndexingEvent.conformanceIndexed(
                        className: suppliedClassInfo.name,
                        protocolName: adoptedProtocol.name,
                        imagePath: imagePath,
                        isSwiftStable: true
                    )
                )
            }

            for ivar in suppliedClassInfo.ivars {
                if let type = ivar.type {
                    setObjCType(type)
                }
            }

            setObjCTypeFromProperties(suppliedClassInfo.properties + suppliedClassInfo.classProperties)
            setObjCTypeFromMethods(suppliedClassInfo.methods + suppliedClassInfo.classMethods)
        }

        // Superclass chains go by name, once every supplied class is read: a
        // supplied superclass can come later in the array than its subclass.
        var suppliedClassGroupByName: [String: ObjCSuppliedClassGroup] = [:]
        for reading in suppliedClassReadings {
            var chain = [reading.info]
            var visitedClassNames: Set<String> = [reading.suppliedClass.name]
            var nextSuperclassName = reading.suppliedClass.superClassName
            while let superclassName = nextSuperclassName, visitedClassNames.insert(superclassName).inserted {
                if let superclassGroup = classByName[superclassName] {
                    chain.append(contentsOf: superclassGroup.info)
                    break
                }
                guard let superclass = suppliedClassInfoByName[superclassName] else { break }
                chain.append(superclass.info)
                nextSuperclassName = superclass.suppliedClass.superClassName
            }
            suppliedClassGroupByName[reading.suppliedClass.name] = ObjCSuppliedClassGroup(
                suppliedClass: reading.suppliedClass,
                info: chain,
                ivarNamesWithUnknownOffset: reading.ivarNamesWithUnknownOffset
            )
            suppliedClassRecordByName[reading.suppliedClass.name] = ObjCSuppliedClassRecord(
                suppliedClass: reading.suppliedClass,
                superclassName: reading.info.superClassName,
                adoptedProtocolNames: reading.info.protocols.map(\.name),
                ivarNamesWithUnknownOffset: reading.ivarNamesWithUnknownOffset
            )
        }

        // `__objc_protolist` carries a full `protocol_t` record for *every*
        // protocol whose `@protocol` declaration was in scope at compile
        // time — including ones merely imported from dependencies (`NSObject`,
        // `NSCopying`, …), not just this image's own. We list all of them:
        // there is no authoritative "defining image" recorded for a protocol
        // (unlike classes, which are emitted exactly once in their own image's
        // `__objc_classlist`), so every attempt at attributing ownership is a
        // heuristic that can silently *drop* an image's real protocols. A
        // previous dependency-closure heuristic did exactly that — see
        // `Documentations/ResolvedIssues/2026-08-05-objc-protocol-ownership-filter.md`.
        let objcProtocols: [any ObjCProtocolProtocol] = machO.objc.protocols64.orEmpty + machO.objc.protocols32.orEmpty

        for objcProtocol in objcProtocols {
            guard let objcProtocolInfo = machO.objcProtocolInfo(of: objcProtocol) else { continue }
            protocolByName[objcProtocolInfo.name] = (objcProtocol, objcProtocolInfo)
            protocolRecordByName[objcProtocolInfo.name] = ObjCProtocolRecord(
                name: objcProtocolInfo.name,
                objcProtocol: objcProtocol,
                adoptedProtocolNames: objcProtocolInfo.protocols.map(\.name)
            )
            eventHandler?(ObjCIndexingEvent.progress(
                phase: .loadingProtocols,
                itemDescription: objcProtocolInfo.name,
                currentCount: protocolByName.count,
                totalCount: objcProtocols.count
            ))
            setObjCTypeFromProperties(objcProtocolInfo.properties + objcProtocolInfo.classProperties)
            setObjCTypeFromMethods(objcProtocolInfo.methods + objcProtocolInfo.classMethods)
        }

        var objcCategories: [any ObjCCategoryProtocol] = []

        objcCategories.append(contentsOf: machO.objc.categories64.orEmpty)
        objcCategories.append(contentsOf: machO.objc.categories32.orEmpty)
        objcCategories.append(contentsOf: machO.objc.nonLazyCategories64.orEmpty)
        objcCategories.append(contentsOf: machO.objc.nonLazyCategories32.orEmpty)
        objcCategories.append(contentsOf: machO.objc.categories2_64.orEmpty)
        objcCategories.append(contentsOf: machO.objc.categories2_32.orEmpty)

        // `__objc_nlcatlist` repeats the categories that implement `+load`
        // from `__objc_catlist`, as the class lists above do.
        var seenCategoryOffsets: Set<Int> = []
        objcCategories = objcCategories.filter { seenCategoryOffsets.insert($0.offset).inserted }

        // One-shot marker that conformance indexing starts; each category
        // extends the conformer set of its target class for every protocol
        // the category adopts.
        eventHandler?(ObjCIndexingEvent.progress(
            phase: .indexingConformances,
            itemDescription: "",
            currentCount: 0,
            totalCount: objcCategories.count
        ))

        // Swift points the `@objc` extensions of a class with resilient
        // ancestry at the class's stub, which names no class: such a category
        // goes under the supplied class's name, the one the class is indexed
        // by. (Those of a class with generic ancestry point at its metadata,
        // which names it, and need nothing here.) Where two supplied classes
        // give the same stub, the first keeps it.
        var suppliedClassNameByStubOffset: [Int: String] = [:]
        for reading in suppliedClassReadings {
            guard let classStubOffset = reading.suppliedClass.classStubOffset,
                  suppliedClassNameByStubOffset[classStubOffset] == nil
            else { continue }
            suppliedClassNameByStubOffset[classStubOffset] = reading.suppliedClass.name
        }

        for objcCategory in objcCategories {
            let suppliedTargetClassName: String? = if suppliedClassNameByStubOffset.isEmpty {
                nil
            } else {
                machO.objcCategoryTargetClassStubOffset(of: objcCategory).flatMap { suppliedClassNameByStubOffset[$0] }
            }
            let categoryInfo: ObjCCategoryInfo? = if let suppliedTargetClassName {
                machO.objcCategoryInfo(of: objcCategory, className: suppliedTargetClassName)
            } else {
                machO.objcCategoryInfo(of: objcCategory)
            }
            guard let objcCategoryInfo = categoryInfo else { continue }
            categoryByName[objcCategoryInfo.uniqueName] = (objcCategory, objcCategoryInfo)
            categoryRecordByName[objcCategoryInfo.uniqueName] = ObjCCategoryRecord(
                uniqueName: objcCategoryInfo.uniqueName,
                objcCategory: objcCategory,
                className: objcCategoryInfo.className,
                adoptedProtocolNames: objcCategoryInfo.protocols.map(\.name),
                isAttributedToSuppliedClass: suppliedTargetClassName != nil
            )
            eventHandler?(ObjCIndexingEvent.progress(
                phase: .loadingCategories,
                itemDescription: objcCategoryInfo.uniqueName,
                currentCount: categoryByName.count,
                totalCount: objcCategories.count
            ))
            setObjCTypeFromProperties(objcCategoryInfo.properties + objcCategoryInfo.classProperties)
            setObjCTypeFromMethods(objcCategoryInfo.methods + objcCategoryInfo.classMethods)

            // Report the conformances this category contributes. Categories
            // extend the conformer set of their target class: every protocol
            // the category adopts makes the target a conformer.
            //
            // The target's Swift stable flag is read from the resolved class
            // record — that resolution crosses image boundaries, since a
            // category's target usually lives in another binary — so category
            // adoptions on bridged classes (e.g. NSError extending Swift error
            // protocols) carry `targetIsSwiftStable == true` and can be
            // surfaced as Swift. An unresolvable target reports `false`,
            // indistinguishable from a resolved non-Swift class.
            //
            // `imagePath` here is *this* image, the one declaring the
            // category — not the image declaring the target class. The two
            // differ for the common case of extending another framework's
            // class. Consumers have always seen it this way; changing it would
            // be a behaviour change, not a fix.
            //
            // A category on a supplied class's stub resolves no class record;
            // the class is a Swift class of the stable ABI all the same.
            let targetIsSwiftStable: Bool
            if suppliedTargetClassName != nil {
                targetIsSwiftStable = true
            } else if let (_, targetClass) = machO.objcCategoryTargetClass(of: objcCategory) {
                targetIsSwiftStable = targetClass.isSwiftStable
            } else {
                targetIsSwiftStable = false
            }

            for adoptedProtocol in objcCategoryInfo.protocols {
                eventHandler?(
                    ObjCIndexingEvent.categoryConformanceIndexed(
                        targetClassName: objcCategoryInfo.className,
                        protocolName: adoptedProtocol.name,
                        imagePath: imagePath,
                        targetIsSwiftStable: targetIsSwiftStable
                    )
                )
            }
        }

        classes = classByName
        suppliedClassGroups = suppliedClassGroupByName
        protocols = protocolByName
        categories = categoryByName
        structs = structsByName
        unions = unionsByName
        classExportStatuses = classExportStatusByName
        storedExportIndex = exportIndex
        classRecords = classRecordByName
        suppliedClassRecords = suppliedClassRecordByName
        protocolRecords = protocolRecordByName
        categoryRecords = categoryRecordByName
    }

    /// Resolve `cls` to its own `ObjCClassInfo` followed by the
    /// `ObjCClassInfo` of every superclass, walking
    /// ``ObjCMetadataSource/objcSuperClass(of:)`` across binary boundaries.
    /// `cache` memoizes info extraction so a deep inheritance chain shared by
    /// many classes is decoded only once.
    ///
    /// How far the walk gets depends on the mode. In image mode every
    /// dependency is mapped into the process, so the chain runs to the root
    /// class. In file mode it can only cross into another binary of the same
    /// dyld shared cache, so a standalone file's chain stops at the first
    /// superclass defined elsewhere — a shorter chain here, and consequently a
    /// `stripOverrides` that strips less.
    ///
    /// The loop walks `MachO.ResolvedSource` rather than `MachO` because one
    /// hop can land in a different binary; the protocol pins that type to
    /// itself, so the type stays put no matter how long the chain runs.
    private func infoWithSuperclasses<Class: ObjCClassProtocol>(class cls: Class, in machO: MachO, cache: inout [String: ObjCClassInfo]) -> [ObjCClassInfo] {
        guard let className = machO.objcClassName(of: cls) else { return [] }

        var currentInfo: ObjCClassInfo?

        if let cacheInfo = cache[className] {
            currentInfo = cacheInfo
        } else {
            let info = machO.objcClassInfo(of: cls)
            currentInfo = info
            cache[className] = info
        }

        guard let currentInfo else { return [] }

        var resultInfos: [ObjCClassInfo] = [currentInfo]

        // A damaged binary can point a superclass back into the chain. The
        // walk stops at the first class it has seen, and at one whose name it
        // cannot read — a class it can neither render nor tell apart from one
        // it has seen.
        var visitedClassNames: Set<String> = [className]

        var machOAndSuperclass: (MachO.ResolvedSource, Class)? = machO.objcSuperClass(of: cls)

        while let currentMachOAndSuperclass = machOAndSuperclass {
            let currentMachO = currentMachOAndSuperclass.0
            let currentSuperclass = currentMachOAndSuperclass.1

            machOAndSuperclass = currentMachO.objcSuperClass(of: currentSuperclass)

            guard let superClassName = currentMachO.objcClassName(of: currentSuperclass),
                  visitedClassNames.insert(superClassName).inserted else { break }

            var superclassInfo: ObjCClassInfo?
            if let cacheInfo = cache[superClassName] {
                superclassInfo = cacheInfo
            } else {
                let info = currentMachO.objcClassInfo(of: currentSuperclass)
                superclassInfo = info
                cache[superClassName] = info
            }
            if let superclassInfo {
                resultInfos.append(superclassInfo)
            }
        }

        return resultInfos
    }

    // MARK: - Interface Query

    /// The class plus its superclass chain for `name`, or `nil` if `name` is
    /// not a class in this image. `info.first` is the class itself.
    ///
    /// A supplied class has no class object to put in the group, so it is
    /// `nil` here too; see ``suppliedClassGroup(forName:)``.
    public func classGroup(forName name: String) -> ObjCClassGroup? {
        classes[name]
    }

    /// The supplied class named `name` with its superclass chain, or `nil` if
    /// no supplied class of that name was indexed. `info.first` is the class
    /// itself.
    public func suppliedClassGroup(forName name: String) -> ObjCSuppliedClassGroup? {
        suppliedClassGroups[name]
    }

    /// The protocol record for `name`, or `nil` if `name` is not a protocol
    /// in this image.
    public func protocolGroup(forName name: String) -> ObjCProtocolGroup? {
        protocols[name]
    }

    /// The category record for `uniqueName`, or `nil` if absent.
    public func categoryGroup(forName uniqueName: String) -> ObjCCategoryGroup? {
        categories[uniqueName]
    }

    // MARK: - Record Query

    /// The record of the class named `name`, or `nil` if `name` is not a
    /// class this image lists. A supplied class has a record of its own; see
    /// ``suppliedClassRecord(forName:)``.
    public func classRecord(forName name: String) -> ObjCClassRecord? {
        classRecords[name]
    }

    /// The record of the protocol named `name`, or `nil` if `name` is not a
    /// protocol in this image.
    public func protocolRecord(forName name: String) -> ObjCProtocolRecord? {
        protocolRecords[name]
    }

    /// The record of the category `uniqueName`, or `nil` if absent.
    public func categoryRecord(forName uniqueName: String) -> ObjCCategoryRecord? {
        categoryRecords[uniqueName]
    }

    /// The record of the supplied class named `name`, or `nil` if no
    /// supplied class of that name was indexed.
    public func suppliedClassRecord(forName name: String) -> ObjCSuppliedClassRecord? {
        suppliedClassRecords[name]
    }

    // MARK: - On-Demand Parsing

    /// The class named `name`'s own `ObjCClassInfo` followed by every
    /// superclass's, parsed now, or `nil` if `name` is not a class this image
    /// lists.
    ///
    /// Parsed with `.recursive` and walked across binaries with
    /// ``ObjCMetadataSource/objcSuperClass(of:)``, exactly as ``prepare()``
    /// read the chain; how far the walk gets depends on the mode, see
    /// ``ObjCMetadataSource/objcSuperClass(of:)``. Pass a `session` when
    /// printing many classes in a row: the superclasses are then parsed once
    /// for all of them. The result is the same with or without one.
    public func classInfoChain(forName name: String, in session: ObjCResolutionSession? = nil) -> [ObjCClassInfo]? {
        guard let record = classRecords[name] else { return nil }
        let chain = infoChain(of: record.objcClass, in: session, keepsOwnInfoInSession: false)
        return chain.isEmpty ? nil : chain
    }

    /// The supplied class named `name`'s own `ObjCClassInfo`, read from its
    /// `class_ro_t` now, followed by those of its superclasses, or `nil` if no
    /// supplied class of that name was indexed.
    ///
    /// The superclasses are found by name in this indexer, as ``prepare()``
    /// found them: a listed superclass brings its whole chain and ends the
    /// walk, a supplied one brings its own information and the walk goes on
    /// to its superclass, and the walk stops at a name the indexer does not
    /// know or has already met. A `session` is used as in
    /// ``classInfoChain(forName:in:)``.
    public func suppliedClassInfoChain(forName name: String, in session: ObjCResolutionSession? = nil) -> [ObjCClassInfo]? {
        guard let record = suppliedClassRecords[name],
              let ownInfo = suppliedClassInfo(of: record.suppliedClass, in: nil)
        else { return nil }

        var chain = [ownInfo]
        var visitedClassNames: Set<String> = [name]
        var nextSuperclassName = record.suppliedClass.superClassName
        while let superclassName = nextSuperclassName, visitedClassNames.insert(superclassName).inserted {
            if let superclassRecord = classRecords[superclassName] {
                chain.append(contentsOf: infoChain(of: superclassRecord.objcClass, in: session, keepsOwnInfoInSession: true))
                break
            }
            guard let superclassRecord = suppliedClassRecords[superclassName],
                  let superclassInfo = suppliedClassInfo(of: superclassRecord.suppliedClass, in: session)
            else { break }
            chain.append(superclassInfo)
            nextSuperclassName = superclassRecord.suppliedClass.superClassName
        }
        return chain
    }

    /// The protocol named `name`'s `ObjCProtocolInfo`, parsed now with
    /// `.recursive`, or `nil` if `name` is not a protocol in this image.
    ///
    /// A `session` keeps the protocol for the next caller in the batch.
    public func protocolInfo(forName name: String, in session: ObjCResolutionSession? = nil) -> ObjCProtocolInfo? {
        guard let record = protocolRecords[name] else { return nil }
        return Self.protocolInfo(of: record.objcProtocol, in: machO, session: session)
    }

    /// The category `uniqueName`'s `ObjCCategoryInfo`, parsed now with
    /// `.recursive`, or `nil` if absent.
    ///
    /// A category goes under the same class name as in ``prepare()``, a
    /// supplied class's among them. It is parsed afresh even with a
    /// `session`: a batch prints each category once.
    public func categoryInfo(forName uniqueName: String, in session: ObjCResolutionSession? = nil) -> ObjCCategoryInfo? {
        guard let record = categoryRecords[uniqueName] else { return nil }
        return categoryInfo(of: record.objcCategory, attributedTo: record.isAttributedToSuppliedClass ? record.className : nil)
    }

    /// The names along the class named `name`'s chain, the class itself
    /// first, as ``classInfoChain(forName:in:)`` lists them — read by following
    /// the superclass pointers, without parsing any member. A supplied
    /// class's chain is followed by name as in
    /// ``suppliedClassInfoChain(forName:in:)``. Empty when `name` is no class
    /// of this image.
    public func superclassNames(ofClassNamed name: String) -> [String] {
        if let record = classRecords[name] {
            return chainNames(of: record.objcClass, ownName: record.name)
        }
        guard let record = suppliedClassRecords[name] else { return [] }

        var names = [name]
        var visitedClassNames: Set<String> = [name]
        var nextSuperclassName = record.suppliedClass.superClassName
        while let superclassName = nextSuperclassName, visitedClassNames.insert(superclassName).inserted {
            if let superclassRecord = classRecords[superclassName] {
                names.append(contentsOf: chainNames(of: superclassRecord.objcClass, ownName: superclassRecord.name))
                break
            }
            guard let superclassRecord = suppliedClassRecords[superclassName] else { break }
            names.append(superclassName)
            nextSuperclassName = superclassRecord.suppliedClass.superClassName
        }
        return names
    }

    /// `objcClass`'s own information followed by its superclasses', walked
    /// as ``prepare()`` walks them. The superclasses go through `session`;
    /// the class itself only when `keepsOwnInfoInSession`, for a class that
    /// is a superclass to the chain being built.
    private func infoChain<Class: ObjCClassProtocol>(
        of objcClass: Class,
        in session: ObjCResolutionSession?,
        keepsOwnInfoInSession: Bool
    ) -> [ObjCClassInfo] {
        guard let className = machO.objcClassName(of: objcClass),
              let ownInfo = Self.classInfo(of: objcClass, in: machO, session: keepsOwnInfoInSession ? session : nil)
        else { return [] }

        var chain = [ownInfo]

        // The walk of `infoWithSuperclasses(class:in:cache:)`: it stops at the
        // first class it has seen and at one whose name it cannot read, and
        // skips a superclass whose information cannot be read.
        var visitedClassNames: Set<String> = [className]
        var machOAndSuperclass: (MachO.ResolvedSource, Class)? = machO.objcSuperClass(of: objcClass)
        while let (currentMachO, currentSuperclass) = machOAndSuperclass {
            machOAndSuperclass = currentMachO.objcSuperClass(of: currentSuperclass)
            guard let superclassName = currentMachO.objcClassName(of: currentSuperclass),
                  visitedClassNames.insert(superclassName).inserted
            else { break }
            if let superclassInfo = Self.classInfo(of: currentSuperclass, in: currentMachO, session: session) {
                chain.append(superclassInfo)
            }
        }
        return chain
    }

    /// The names of `objcClass`'s chain, walked as
    /// ``infoChain(of:in:keepsOwnInfoInSession:)`` walks it but reading only
    /// each superclass's name.
    private func chainNames<Class: ObjCClassProtocol>(of objcClass: Class, ownName: String) -> [String] {
        guard let className = machO.objcClassName(of: objcClass) else { return [] }

        var names = [ownName]
        var visitedClassNames: Set<String> = [className]
        var machOAndSuperclass: (MachO.ResolvedSource, Class)? = machO.objcSuperClass(of: objcClass)
        while let (currentMachO, currentSuperclass) = machOAndSuperclass {
            machOAndSuperclass = currentMachO.objcSuperClass(of: currentSuperclass)
            guard let superclassName = currentMachO.objcClassName(of: currentSuperclass),
                  visitedClassNames.insert(superclassName).inserted
            else { break }
            names.append(superclassName)
        }
        return names
    }

    private static func classInfo<Source: ObjCMetadataSource, Class: ObjCClassProtocol>(
        of objcClass: Class,
        in source: Source,
        session: ObjCResolutionSession?
    ) -> ObjCClassInfo? {
        guard let session else { return source.objcClassInfo(of: objcClass) }
        return session.classInfo(forKey: ObjCResolutionSession.Key(record: .classObject(offset: objcClass.offset), in: source)) {
            source.objcClassInfo(of: objcClass)
        }
    }

    private static func protocolInfo<Source: ObjCMetadataSource, ObjCProtocol: ObjCProtocolProtocol>(
        of objcProtocol: ObjCProtocol,
        in source: Source,
        session: ObjCResolutionSession?
    ) -> ObjCProtocolInfo? {
        guard let session else { return source.objcProtocolInfo(of: objcProtocol) }
        return session.protocolInfo(forKey: ObjCResolutionSession.Key(record: .protocolRecord(offset: objcProtocol.offset), in: source)) {
            source.objcProtocolInfo(of: objcProtocol)
        }
    }

    /// A supplied class's own information, read from its `class_ro_t` as
    /// ``prepare()`` reads it.
    private func suppliedClassInfo(of suppliedClass: ObjCSuppliedClass, in session: ObjCResolutionSession?) -> ObjCClassInfo? {
        func read() -> ObjCClassInfo? {
            machO.objcClassInfo(
                readOnlyDataOffset: suppliedClass.readOnlyDataOffset,
                metaclassReadOnlyDataOffset: suppliedClass.metaclassReadOnlyDataOffset,
                name: suppliedClass.name,
                superClassName: suppliedClass.superClassName
            )?.info
        }
        guard let session else { return read() }
        let record = ObjCResolutionSession.Record.suppliedClass(indexer: ObjectIdentifier(self), name: suppliedClass.name)
        return session.classInfo(forKey: ObjCResolutionSession.Key(record: record, in: machO), parsing: read)
    }

    private func categoryInfo<Category: ObjCCategoryProtocol>(of objcCategory: Category, attributedTo suppliedClassName: String?) -> ObjCCategoryInfo? {
        if let suppliedClassName {
            machO.objcCategoryInfo(of: objcCategory, className: suppliedClassName)
        } else {
            machO.objcCategoryInfo(of: objcCategory)
        }
    }

    // MARK: - Export Query

    /// Whether an exported symbol publishes the class object of the class
    /// named `className` — read during ``prepare()``, see ``ObjCExportIndex``.
    ///
    /// `nil` when this image lists no class object of that name: a class of
    /// another image, whose export this image cannot speak for (`NSArray`
    /// asked of Foundation, which leaves it to CoreFoundation), and a class
    /// the host supplied, which has no class object to judge. A host marks a
    /// class only on ``ObjCExportStatus/isDefinitelyNotExported``; every other
    /// answer, `nil` among them, is no evidence.
    public func exportStatus(ofClassNamed className: String) -> ObjCExportStatus? {
        classExportStatuses[className]
    }

    /// The export index ``prepare()`` built, for a renderer to judge the ivars
    /// of the one class it renders; `nil` before ``prepare()``.
    ///
    /// The ivars are judged there rather than here because reading where an
    /// ivar keeps its offset means reading the class's ivar list once more,
    /// and in image mode every such read probes the memory first: done for
    /// every class during ``prepare()``, it added about 4% to it on AppKit,
    /// for verdicts a host reads one class at a time.
    package var exportIndex: ObjCExportIndex? {
        storedExportIndex
    }

    /// Names of every class in this image, the supplied classes among them
    /// (`__objc_classlist` order is not preserved — dictionary iteration
    /// order).
    public var classNames: [String] {
        Array(classes.keys) + Array(suppliedClassGroups.keys)
    }

    public var protocolNames: [String] {
        Array(protocols.keys)
    }

    public var categoryNames: [String] {
        Array(categories.keys)
    }

    public var structNames: [String] {
        Array(structs.keys)
    }

    public var unionNames: [String] {
        Array(unions.keys)
    }

    /// Whether a C `struct` named `name` was harvested from this image —
    /// used by `ObjCRenderingContext` to decide whether a referenced struct
    /// should be emitted inline or left as a forward declaration.
    public func containsStruct(named name: String) -> Bool {
        structs[name] != nil
    }

    public func containsUnion(named name: String) -> Bool {
        unions[name] != nil
    }

    /// The rendered interface of the C `struct` named `name`, or `nil` if
    /// absent. The `context` is supplied by the caller because it depends on
    /// per-request generation options.
    public func structSemanticString(forName name: String, context: ObjCRenderingContext<MachO>) -> SemanticString? {
        structs[name]?.semanticString(isStruct: true, context: context)
    }

    public func unionSemanticString(forName name: String, context: ObjCRenderingContext<MachO>) -> SemanticString? {
        unions[name]?.semanticString(isStruct: false, context: context)
    }

}
