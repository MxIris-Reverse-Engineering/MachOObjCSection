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
/// superclass's and its protocols' names. No member is kept: the members are
/// parsed when they are asked for, by ``classInfoChain(forName:in:)`` and its
/// siblings, with the options `prepare()` reads them with once to harvest
/// their relationships and type encodings. A caller printing many
/// declarations in a row passes one ``ObjCResolutionSession`` to every call,
/// which keeps the superclasses and protocols it parsed until it is released.
///
/// In image mode a declaration is read as it is in memory when it is parsed,
/// not as it was when `prepare()` walked the image. The Swift runtime
/// rewrites the `class_ro_t` of a class whose layout it settles at run time —
/// its ivar offsets among it — when it first initializes the class, so two
/// readings of one class in one process can differ. A file's bytes do not
/// change, so in file mode they cannot.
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
/// are looked up through ``suppliedClassRecord(forName:)`` and
/// ``suppliedClassInfoChain(forName:in:)`` rather than
/// ``classRecord(forName:)`` and ``classInfoChain(forName:in:)``, since no class
/// object stands behind them.
///
/// ## Export verdicts
///
/// `prepare()` also reads, for every listed class, whether an exported symbol
/// publishes its class object (``exportStatus(ofClassNamed:)``), so a host can
/// mark a whole class list without printing anything, and
/// `ObjCInterfaceBuilder` filters by the same verdicts. The cost is one pass
/// over the export trie and a set lookup per class.
///
/// ## Relationships
///
/// This index answers "what is in this binary". "What subclasses what" and
/// "what adopts what" it answers only for a caller that asks at `init`: with
/// `recordsRelationships: true`, `prepare()` also builds an
/// ``ObjCRelationshipTable``, kept as ``relationshipTable``. The table costs
/// time and memory proportional to the binary's class and category count, so
/// it is off by default and costs nothing then. Either way the relationships
/// are broadcast through ``ObjCIndexingEvent`` as the walk discovers them.
///
/// `@unchecked Sendable`: the stored `MachOObjCSection` records are not
/// themselves `Sendable`, but `machO` is an immutable `let` and every
/// dictionary is mutex-guarded and only read once `prepare()` returns. The
/// on-demand parsing reads `machO` and the records and writes nothing of the
/// indexer's, so any number of tasks can parse at once; what they share is
/// the session they are given, which locks for itself.
public final class ObjCInterfaceIndexer<MachO: ObjCMetadataSource>: @unchecked Sendable {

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

        /// Whether the encodings show this definition is a C++ class: its tag
        /// carries template arguments, or a field is a virtual table pointer
        /// or names a C++ record (``ObjCType/namesCPlusPlusRecord``).
        var namesCPlusPlusRecord: Bool {
            name.contains("<") || fields.contains(where: \.namesCPlusPlusRecord)
        }

        /// This definition with its fields named from `fieldNameIndexes` when
        /// at least one of its fields has no name: the first index that names
        /// its tag and layout gives every field. A definition whose fields are
        /// all named, and one no index names, is returned unchanged.
        func namingFields(isStruct: Bool, from fieldNameIndexes: [ObjCFieldNameIndex]) -> CStructOrUnion {
            guard numberOfHasNameFields < fields.count else { return self }
            let type: ObjCType = isStruct
                ? .struct(name: name, fields: fields)
                : .union(name: name, fields: fields)
            for fieldNameIndex in fieldNameIndexes {
                if let namedFields = fieldNameIndex.namedFields(for: type) {
                    return CStructOrUnion(name: name, fields: namedFields)
                }
            }
            return self
        }

        /// The fields as ``semanticString(isStruct:context:)`` prints them
        /// between the braces: one field a line, indented one level,
        /// beginning and ending with a line break.
        @SemanticStringBuilder
        func membersSemanticString(context: ObjCRenderingContext<MachO>) -> SemanticString {
            MemberList(level: 1) {
                for (index, field) in fields.enumerated() {
                    field.semanticString(fallbackName: "x\(index)", level: 1, context: context)
                }
            }
        }

        @SemanticStringBuilder
        func semanticString(isStruct: Bool, context: ObjCRenderingContext<MachO>) -> SemanticString {
            Keyword(isStruct ? "struct" : "union")
            Space()
            TypeName(kind: .other, name)
            Joined {
                membersSemanticString(context: context)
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
    /// reassigned; `prepare()` reads it to populate the data store below, and
    /// the on-demand parsing reads it again for the members.
    private let machO: MachO

    /// The image path recorded into every emitted event. Passed
    /// explicitly rather than derived from `machO.imagePath`: an indexer may
    /// be constructed from a path that differs from the resolved image own
    /// path — e.g. in Debug builds a main-executable stub path resolves to a
    /// sibling `.debug.dylib` image whose `imagePath` is not the stub one.
    private let imagePath: String

    // MARK: - Interface Data Store

    // `@Mutex` (FrameworkToolbox) expands each store below into an
    // `os_unfair_lock`-backed box named `_structs` and so on, plus get / set /
    // `_modify` accessors. `_modify` is why the macro is used rather than a
    // hand-written box: it makes `structs[name] = value` one read-modify-write
    // under a single lock acquisition, where a get/set-only property would
    // release the lock in between.
    //
    // That lock is not reentrant, so a `_modify` on one of these must not
    // reach back into the same property — every access here is a plain
    // read or write of one key.
    //
    // `prepare()` writes each store once, at its end; afterwards they are
    // only read. No member of a class, protocol or category is stored: the
    // records say where to parse them from.

    @Mutex
    private var structs: [String: CStructOrUnion] = [:]

    @Mutex
    private var unions: [String: CStructOrUnion] = [:]

    /// The names in ``structs`` and ``unions`` whose definitions the
    /// encodings show to be C++ classes; see ``isCPlusPlusStruct(named:)``.
    @Mutex
    private var cPlusPlusStructNames: Set<String> = []

    @Mutex
    private var cPlusPlusUnionNames: Set<String> = []

    /// The named struct and union definitions in this image's own instance
    /// variables, nested ones included — those of the supplied classes too.
    /// A listed definition with an unnamed field takes its names from here
    /// before it looks at an index the caller passes; see
    /// ``structSemanticString(forName:context:fieldNameIndex:)``.
    @Mutex
    private var ownFieldNameIndex = ObjCFieldNameIndex()

    @Mutex
    private var classExportStatuses: [String: ObjCExportStatus] = [:]

    @Mutex
    private var classRecords: [String: ObjCClassRecord] = [:]

    @Mutex
    private var suppliedClassRecords: [String: ObjCSuppliedClassRecord] = [:]

    @Mutex
    private var protocolRecords: [String: ObjCProtocolRecord] = [:]

    @Mutex
    private var swiftDefinedProtocolNames: Set<String> = []

    @Mutex
    private var categoryRecords: [String: ObjCCategoryRecord] = [:]

    @Mutex
    private var storedExportIndex: ObjCExportIndex?

    @Mutex
    private var storedRelationshipTable: ObjCRelationshipTable?

    private let suppliedClasses: [ObjCSuppliedClass]

    private let recordsRelationships: Bool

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
    ///     read at its offset; ``suppliedClassRecord(forName:)`` then returns
    ///     `nil` for it.
    ///   - recordsRelationships: Whether ``prepare()`` also builds
    ///     ``relationshipTable``: which class subclasses which and which adopts
    ///     which protocol, both ways round, the supplied classes among them.
    ///     `false` by default, since the table takes time to build and memory
    ///     to keep. It needs no `eventHandler`, and changes neither the events
    ///     nor anything else the index answers.
    ///   - eventHandler: Receives progress and relationship events during
    ///     ``prepare()``.
    ///
    ///     **The relationship events are delivered only through this handler.**
    ///     Without one, the indexer still keeps each declaration's direct
    ///     relationships in its record — ``ObjCClassRecord/superclassName``,
    ///     the records' `adoptedProtocolNames`, ``ObjCCategoryRecord/className``
    ///     — and ``superclassNames(ofClassNamed:)`` walks a class's chain, but
    ///     the events themselves (with their order, the supplied classes'
    ///     relationships as discovered, and everything the stream reports
    ///     beyond those fields) cannot be replayed after ``prepare()``. A
    ///     caller that consumes the event stream must install the handler
    ///     here, at construction.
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
        recordsRelationships: Bool = false,
        eventHandler: (@Sendable (ObjCIndexingEvent) -> Void)? = nil
    ) {
        self.machO = machO
        self.imagePath = imagePath
        self.suppliedClasses = suppliedClasses
        self.recordsRelationships = recordsRelationships
        self.eventHandler = eventHandler
    }

    // MARK: - Preparation

    /// Parse this indexer's Mach-O image (`machO`, bound at `init`) into the
    /// data store: a record of every class / protocol / category, the C
    /// struct / union definitions harvested from their type encodings, the
    /// named definitions nested in the instance variables (which name the
    /// fields of a listed definition when it prints), and the export verdicts
    /// of the listed classes. With `recordsRelationships`, also the
    /// ``relationshipTable``.
    ///
    /// Each class, protocol and category is parsed in full once, with the
    /// options the on-demand parsing uses; its relationships and type
    /// encodings are read off that, and then only its record is kept. No
    /// superclass is parsed: the relationships need only the superclass's
    /// name, and the structs only the class's own members.
    ///
    /// Call once after construction, after which the store is only read.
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
    ///   twice and replays the whole event stream. The store, the
    ///   ``relationshipTable`` included, is overwritten wholesale so it
    ///   survives that, but a consumer accumulating events will see every
    ///   relationship a second time. Deduplicate, or call this once per
    ///   indexer.
    ///
    /// - **The events only exist while this runs.** None is retained
    ///   afterwards, so a consumer's own tables are being filled *during* this
    ///   call, not sitting ready before it. Queries against them belong after
    ///   this returns. What does stay is the ``relationshipTable`` of an
    ///   indexer created with `recordsRelationships: true`: it is built during
    ///   the same walk, in the order of the events, and is there once this
    ///   returns.
    ///
    /// - **The handler's execution context is not promised.** See the
    ///   `eventHandler` parameter of ``init(machO:imagePath:suppliedClasses:recordsRelationships:eventHandler:)``.
    public func prepare() async throws {
        var structsByName: [String: CStructOrUnion] = [:]
        var unionsByName: [String: CStructOrUnion] = [:]
        var cPlusPlusStructNameSet: Set<String> = []
        var cPlusPlusUnionNameSet: Set<String> = []
        var classExportStatusByName: [String: ObjCExportStatus] = [:]
        var classRecordByName: [String: ObjCClassRecord] = [:]
        var suppliedClassRecordByName: [String: ObjCSuppliedClassRecord] = [:]
        var protocolRecordByName: [String: ObjCProtocolRecord] = [:]
        var swiftDefinedProtocolNameSet: Set<String> = []
        var categoryRecordByName: [String: ObjCCategoryRecord] = [:]
        var fieldNameIndex = ObjCFieldNameIndex()
        var relationshipTableBuilder = recordsRelationships ? ObjCRelationshipTable.Builder(imagePath: imagePath) : nil

        // One pass over the export trie, then a set lookup per class.
        let exportIndex = ObjCExportIndex(machO: machO)

        func setObjCType(_ type: ObjCType) {
            switch type {
            case .struct(let name, let fields):
                if let name {
                    let newStruct = CStructOrUnion(name: name, fields: fields ?? [])
                    guard !newStruct.hasBitFieldOnly else { return }
                    // Every definition of the tag is judged, not only the
                    // one kept: the one kept is chosen by its named fields,
                    // and another spelling may expand a templated member the
                    // kept one does not.
                    if newStruct.namesCPlusPlusRecord {
                        cPlusPlusStructNameSet.insert(name)
                    }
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
                    if newUnion.namesCPlusPlusRecord {
                        cPlusPlusUnionNameSet.insert(name)
                    }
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
            guard let objcClassInfo = ownInfo(of: objcClass) else { continue }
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
                currentCount: classRecordByName.count,
                totalCount: classCount
            ))

            // Report the relationships this record carries. The class info is
            // already extracted — `superClassName` was resolved through
            // MachO's bind/rebase walking by `objcClassInfo(of:)`, so we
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

            relationshipTableBuilder?.recordClass(
                named: objcClassInfo.name,
                superclassName: objcClassInfo.superClassName,
                adoptedProtocolNames: objcClassInfo.protocols.map(\.name),
                isSwiftStable: objcClass.isSwiftStable
            )

            for ivar in objcClassInfo.ivars {
                if let type = ivar.type {
                    setObjCType(type)
                    fieldNameIndex.harvestInstanceVariable(type: type)
                }
            }

            setObjCTypeFromProperties(objcClassInfo.properties + objcClassInfo.classProperties)
            setObjCTypeFromMethods(objcClassInfo.methods + objcClassInfo.classMethods)
        }

        // The supplied classes, read from their `class_ro_t` and reported the
        // way the listed classes are. All three kinds are Swift classes of the
        // stable ABI. Their superclass chains go by name and are walked when
        // asked for, see `suppliedClassInfoChain(forName:in:)`.
        var readSuppliedClasses: [ObjCSuppliedClass] = []

        for suppliedClass in candidateSuppliedClasses {
            guard classRecordByName[suppliedClass.name] == nil,
                  let (suppliedClassInfo, ivarNamesWithUnknownOffset) = machO.objcClassInfo(
                      readOnlyDataOffset: suppliedClass.readOnlyDataOffset,
                      metaclassReadOnlyDataOffset: suppliedClass.metaclassReadOnlyDataOffset,
                      name: suppliedClass.name,
                      superClassName: suppliedClass.superClassName
                  )
            else { continue }
            readSuppliedClasses.append(suppliedClass)
            suppliedClassRecordByName[suppliedClass.name] = ObjCSuppliedClassRecord(
                suppliedClass: suppliedClass,
                superclassName: suppliedClassInfo.superClassName,
                adoptedProtocolNames: suppliedClassInfo.protocols.map(\.name),
                ivarNamesWithUnknownOffset: ivarNamesWithUnknownOffset
            )
            eventHandler?(ObjCIndexingEvent.progress(
                phase: .loadingClasses,
                itemDescription: suppliedClassInfo.name,
                currentCount: classRecordByName.count + suppliedClassRecordByName.count,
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

            relationshipTableBuilder?.recordClass(
                named: suppliedClassInfo.name,
                superclassName: suppliedClassInfo.superClassName,
                adoptedProtocolNames: suppliedClassInfo.protocols.map(\.name),
                isSwiftStable: true
            )

            for ivar in suppliedClassInfo.ivars {
                if let type = ivar.type {
                    setObjCType(type)
                    fieldNameIndex.harvestInstanceVariable(type: type)
                }
            }

            setObjCTypeFromProperties(suppliedClassInfo.properties + suppliedClassInfo.classProperties)
            setObjCTypeFromMethods(suppliedClassInfo.methods + suppliedClassInfo.classMethods)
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
            // Judged for every record, not only the one kept: Swift and clang
            // name their records of one protocol differently, so the linker
            // keeps both.
            if ObjCProtocolRecord.isSwiftDefined(name: objcProtocolInfo.name, flags: objcProtocol.flags) {
                swiftDefinedProtocolNameSet.insert(objcProtocolInfo.name)
            }
            protocolRecordByName[objcProtocolInfo.name] = ObjCProtocolRecord(
                name: objcProtocolInfo.name,
                objcProtocol: objcProtocol,
                adoptedProtocolNames: objcProtocolInfo.protocols.map(\.name)
            )
            eventHandler?(ObjCIndexingEvent.progress(
                phase: .loadingProtocols,
                itemDescription: objcProtocolInfo.name,
                currentCount: protocolRecordByName.count,
                totalCount: objcProtocols.count
            ))
            relationshipTableBuilder?.recordProtocol(
                named: objcProtocolInfo.name,
                adoptedProtocolNames: objcProtocolInfo.protocols.map(\.name)
            )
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
        for suppliedClass in readSuppliedClasses {
            guard let classStubOffset = suppliedClass.classStubOffset,
                  suppliedClassNameByStubOffset[classStubOffset] == nil
            else { continue }
            suppliedClassNameByStubOffset[classStubOffset] = suppliedClass.name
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
                currentCount: categoryRecordByName.count,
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

            relationshipTableBuilder?.recordCategory(
                named: objcCategoryInfo.uniqueName,
                ofClassNamed: objcCategoryInfo.className,
                adoptedProtocolNames: objcCategoryInfo.protocols.map(\.name),
                isSwiftStable: targetIsSwiftStable
            )
        }

        structs = structsByName
        unions = unionsByName
        cPlusPlusStructNames = cPlusPlusStructNameSet
        cPlusPlusUnionNames = cPlusPlusUnionNameSet
        ownFieldNameIndex = fieldNameIndex
        classExportStatuses = classExportStatusByName
        storedExportIndex = exportIndex
        classRecords = classRecordByName
        suppliedClassRecords = suppliedClassRecordByName
        protocolRecords = protocolRecordByName
        swiftDefinedProtocolNames = swiftDefinedProtocolNameSet
        categoryRecords = categoryRecordByName
        storedRelationshipTable = relationshipTableBuilder?.makeTable { className in
            guard let record = classRecordByName[className] else { return [] }
            return Array(chainNames(of: record.objcClass, ownName: record.name).dropFirst())
        }
    }

    /// `objcClass`'s own `ObjCClassInfo`, or `nil` when its name or its
    /// information cannot be read — the class is then left out of the index.
    private func ownInfo<Class: ObjCClassProtocol>(of objcClass: Class) -> ObjCClassInfo? {
        guard machO.objcClassName(of: objcClass) != nil else { return nil }
        return machO.objcClassInfo(of: objcClass)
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

    /// Whether Swift source declares the protocol named `name`, as far as the
    /// image tells; `false` for a name that is no protocol of the image.
    ///
    /// Told by the bit the Swift compiler sets in the protocol's record
    /// (`ProtocolDescriptorFlags::IsSwift`), or by a runtime name Swift
    /// mangled itself (`_TtP…_`). One kind of protocol has neither: one
    /// renamed with `@objc(Name)` whose only record in the image was written
    /// by clang, for Objective-C code that reaches it through a `-Swift.h`
    /// header.
    public func isSwiftDefinedProtocol(named name: String) -> Bool {
        swiftDefinedProtocolNames.contains(name)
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

    // MARK: - Relationships

    /// The image's class inheritance and protocol adoption, complete once
    /// ``prepare()`` returns; `nil` before that, and unless the indexer was
    /// created with `recordsRelationships: true`.
    ///
    /// A value: a caller that needs nothing else of the index can keep the
    /// table and let the indexer go.
    public var relationshipTable: ObjCRelationshipTable? {
        storedRelationshipTable
    }

    // MARK: - On-Demand Parsing

    /// The class named `name`'s own `ObjCClassInfo` followed by every
    /// superclass's, parsed now, or `nil` if `name` is not a class this image
    /// lists.
    ///
    /// Parsed with `.recursive` and walked across binaries with
    /// ``ObjCMetadataSource/objcSuperClass(of:)``; how far the walk gets
    /// depends on the mode, see ``ObjCMetadataSource/objcSuperClass(of:)``.
    /// In image mode the classes are read as they are now: one the Swift
    /// runtime initialized since an earlier call can read differently, see
    /// the type's documentation. Pass a `session` when
    /// printing many classes in a row: the superclasses are then parsed once
    /// for all of them. In file mode the result is the same with or without
    /// one. In image mode a session keeps each superclass as it first read
    /// it, so a superclass the runtime rewrote after that reads as it was in
    /// this chain, while the class itself is always read now
    /// (``ObjCResolutionSession``).
    public func classInfoChain(forName name: String, in session: ObjCResolutionSession? = nil) -> [ObjCClassInfo]? {
        guard let record = classRecords[name] else { return nil }
        let chain = infoChain(of: record.objcClass, in: session, keepsOwnInfoInSession: false)
        return chain.isEmpty ? nil : chain
    }

    /// The supplied class named `name`'s own `ObjCClassInfo`, read from its
    /// `class_ro_t` now, followed by those of its superclasses, or `nil` if no
    /// supplied class of that name was indexed.
    ///
    /// The superclasses are found by name in this indexer: a listed
    /// superclass brings its whole chain and ends the walk, a supplied one
    /// brings its own information and the walk goes on to its superclass, and
    /// the walk stops at a name the indexer does not know or has already met. A `session` is used as in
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
    /// first — read by following the superclass pointers, without parsing any
    /// member. A supplied class's chain is followed by name as in
    /// ``suppliedClassInfoChain(forName:in:)``. Empty when `name` is no class
    /// of this image.
    ///
    /// When the information of every class along the chain can be read, these
    /// are the names of ``classInfoChain(forName:in:)``'s (or
    /// ``suppliedClassInfoChain(forName:in:)``'s) elements, in the same order.
    /// The walk itself does not read that information, so the two part where
    /// it cannot be read: a superclass whose information cannot be read is
    /// still named here, where ``classInfoChain(forName:in:)`` skips it and
    /// ``suppliedClassInfoChain(forName:in:)`` stops before a supplied one;
    /// and a class whose own information cannot be read still has its names
    /// here, where both return `nil`.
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

    /// What the class named `name`, the protocol named `name` and the category
    /// `uniqueName` declare themselves, for ``members(ofClassNamed:)`` and its
    /// siblings: no superclass, and of the protocols only their names.
    func ownClassInfo(forName name: String) -> ObjCClassInfo? {
        if let record = classRecords[name] {
            return machO.objcClassInfo(of: record.objcClass, options: .headerDump)
        }
        guard let suppliedClass = suppliedClassRecords[name]?.suppliedClass else { return nil }
        return machO.objcClassInfo(
            readOnlyDataOffset: suppliedClass.readOnlyDataOffset,
            metaclassReadOnlyDataOffset: suppliedClass.metaclassReadOnlyDataOffset,
            name: suppliedClass.name,
            superClassName: suppliedClass.superClassName,
            options: .headerDump
        )?.info
    }

    func ownProtocolInfo(forName name: String) -> ObjCProtocolInfo? {
        protocolRecords[name].flatMap { machO.objcProtocolInfo(of: $0.objcProtocol, options: .directProtocolNames) }
    }

    func ownCategoryInfo(forName uniqueName: String) -> ObjCCategoryInfo? {
        guard let record = categoryRecords[uniqueName] else { return nil }
        return if record.isAttributedToSuppliedClass, let className = record.className {
            machO.objcCategoryInfo(of: record.objcCategory, className: className, options: .headerDump)
        } else {
            machO.objcCategoryInfo(of: record.objcCategory, options: .headerDump)
        }
    }

    /// The virtual address `rawValue`, a method record's `imp` field, points
    /// at; `nil` when it holds no usable pointer.
    func resolvedAddress(ofImplementation rawValue: UInt64) -> UInt64? {
        rawValue == 0 ? nil : machO.objcResolvedIMPAddress(forRawValue: rawValue)
    }

    /// `objcClass`'s own information followed by its superclasses', walked
    /// across binaries. The superclasses go through `session`;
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

        // A damaged binary can point a superclass back into the chain, so the
        // walk stops at the first class it has seen, and at one whose name it
        // cannot read — a class it can neither render nor tell apart from one
        // it has seen. A superclass whose information cannot be read is
        // skipped.
        //
        // In image mode every dependency is mapped into the process, so the
        // chain runs to the root class. In file mode it can only cross into
        // another binary of the same dyld shared cache, so a standalone file's
        // chain stops at the first superclass defined elsewhere — a shorter
        // chain, and consequently a `stripOverrides` that strips less. The
        // loop walks `MachO.ResolvedSource` rather than `MachO` because one hop
        // can land in a different binary; the protocol pins that type to
        // itself, so the type stays put however long the chain runs.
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
        Array(classRecords.keys) + Array(suppliedClassRecords.keys)
    }

    public var protocolNames: [String] {
        Array(protocolRecords.keys)
    }

    public var categoryNames: [String] {
        Array(categoryRecords.keys)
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

    /// Whether the type encodings show that the `struct` named `name` is a C++
    /// class: its tag carries template arguments, or somewhere in its fields —
    /// nested definitions, array elements and pointees included — is a tag
    /// with template arguments or a virtual table pointer (`_vptr$…`).
    /// Every definition of the tag the encodings spell counts, not only the
    /// one ``structSemanticString(forName:context:fieldNameIndex:)`` prints.
    ///
    /// `false` for a name the image has no struct of, and for a definition the
    /// encodings cannot tell from C — a C++ class without either encodes as a
    /// C struct would, so `false` does not say the struct is C.
    public func isCPlusPlusStruct(named name: String) -> Bool {
        cPlusPlusStructNames.contains(name)
    }

    /// Whether the type encodings show that the `union` named `name` is a C++
    /// one, judged as ``isCPlusPlusStruct(named:)`` judges a struct.
    public func isCPlusPlusUnion(named name: String) -> Bool {
        cPlusPlusUnionNames.contains(name)
    }

    /// The rendered interface of the C `struct` named `name`, or `nil` if
    /// absent. The `context` is supplied by the caller because it depends on
    /// per-request generation options.
    ///
    /// A method's or a property's type encoding names no field, so a struct
    /// this image only passes around is listed with unnamed fields, which
    /// print as `x0`, `x1`, …. When at least one field of the definition has
    /// no name, its fields are taken from, in this order:
    ///
    /// 1. the named definitions nested in this image's own instance
    ///    variables — `CGPoint` inside a `CGRect` ivar — which ``prepare()``
    ///    collected;
    /// 2. `fieldNameIndex`, what the caller collected elsewhere, typically
    ///    from the instance variables of every image of a dyld shared cache.
    ///
    /// The first that names the definition's tag and layout with one set of
    /// names gives every field, nested names and object class names
    /// included (``ObjCFieldNameIndex/namedFields(for:)``). A definition whose
    /// fields are all named prints as it is. Only the printing changes: the
    /// definition stays as the encodings spell it, so ``structNames``,
    /// ``containsStruct(named:)`` and the API snapshots built from this index
    /// do not depend on either source.
    public func structSemanticString(
        forName name: String,
        context: ObjCRenderingContext<MachO>,
        fieldNameIndex: ObjCFieldNameIndex = ObjCFieldNameIndex()
    ) -> SemanticString? {
        structs[name]?
            .namingFields(isStruct: true, from: [ownFieldNameIndex, fieldNameIndex])
            .semanticString(isStruct: true, context: context)
    }

    /// The rendered interface of the C `union` named `name`, or `nil` if
    /// absent. Unnamed fields are named as
    /// ``structSemanticString(forName:context:fieldNameIndex:)`` names them.
    public func unionSemanticString(
        forName name: String,
        context: ObjCRenderingContext<MachO>,
        fieldNameIndex: ObjCFieldNameIndex = ObjCFieldNameIndex()
    ) -> SemanticString? {
        unions[name]?
            .namingFields(isStruct: false, from: [ownFieldNameIndex, fieldNameIndex])
            .semanticString(isStruct: false, context: context)
    }

    /// The fields of the `struct` named `name` as
    /// ``structSemanticString(forName:context:fieldNameIndex:)`` prints them
    /// between its braces — field names borrowed alike — one field a line,
    /// indented one level, beginning and ending with a line break; `nil` if
    /// absent.
    ///
    /// For a host that prints the struct's fields inside a declaration of its
    /// own, such as a C++ class whose definition the encodings also spell
    /// (``isCPlusPlusStruct(named:)``). The definition printed with these
    /// lines between `struct <name> {` and `}` is exactly what
    /// ``structSemanticString(forName:context:fieldNameIndex:)`` returns.
    public func structMembersSemanticString(
        forName name: String,
        context: ObjCRenderingContext<MachO>,
        fieldNameIndex: ObjCFieldNameIndex = ObjCFieldNameIndex()
    ) -> SemanticString? {
        structs[name]?
            .namingFields(isStruct: true, from: [ownFieldNameIndex, fieldNameIndex])
            .membersSemanticString(context: context)
    }

    /// The fields of the `union` named `name`, as
    /// ``structMembersSemanticString(forName:context:fieldNameIndex:)`` gives
    /// a struct's; `nil` if absent.
    public func unionMembersSemanticString(
        forName name: String,
        context: ObjCRenderingContext<MachO>,
        fieldNameIndex: ObjCFieldNameIndex = ObjCFieldNameIndex()
    ) -> SemanticString? {
        unions[name]?
            .namingFields(isStruct: false, from: [ownFieldNameIndex, fieldNameIndex])
            .membersSemanticString(context: context)
    }

}
