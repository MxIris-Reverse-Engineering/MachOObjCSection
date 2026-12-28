/// What one image's Objective-C metadata says about how its classes and
/// protocols relate, by runtime name, both ways round: a class's superclass
/// and a superclass's subclasses, the protocols a class adopts, by itself or
/// through a category, and a protocol's adopters, the protocols a protocol
/// refines and those refining it.
///
/// ``ObjCInterfaceIndexer`` builds one during ``ObjCInterfaceIndexer/prepare()``
/// when it is created with `recordsRelationships: true`; see
/// ``ObjCInterfaceIndexer/relationshipTable``.
///
/// The table speaks for its own image only. A relationship it records can name
/// a class or protocol another image declares, and the relationships other
/// images record about this image's classes are in their tables. It holds
/// names and nothing of the image, so it outlives the indexer.
public struct ObjCRelationshipTable: Sendable {
    /// A class on the subclass or adopter side of a relationship.
    public struct ClassReference: Hashable, Sendable {
        public let className: String

        /// The image that recorded the relationship. For an adoption a category
        /// adds, that is the category's image, not the class's.
        public let imagePath: String

        /// Whether the class object marks a Swift class of the stable ABI. For
        /// an adoption a category adds, `false` also when the class the
        /// category extends could not be resolved.
        public let isSwiftStable: Bool
    }

    /// What the image records of a class it declares.
    private struct ClassFacts {
        let superclassName: String?

        let adoptedProtocolNames: [String]

        let isSwiftStable: Bool
    }

    /// The path the image was indexed under.
    public let imagePath: String

    /// The names of the classes the image declares: the listed ones in
    /// `__objc_classlist` order, then those the host supplied
    /// (``ObjCSuppliedClass``) in the order given.
    public let classNames: [String]

    /// The names of the protocols the image carries, in `__objc_protolist`
    /// order — every protocol whose declaration was in scope when the image
    /// was compiled, not only the image's own.
    public let protocolNames: [String]

    /// The names of the classes, whichever image declares them, that a category
    /// of this image makes adopt a protocol, each once, in the order the image
    /// lists the categories.
    public let categoryAdopterNames: [String]

    /// The names of the classes, whichever image declares them, that a category
    /// of this image extends, each once, in the order the image lists the
    /// categories.
    public let categorizedClassNames: [String]

    private let categoryNamesByClassName: [String: [String]]

    private let classFactsByName: [String: ClassFacts]

    private let categoryAdoptedProtocolNamesByClassName: [String: [String]]

    private let adoptedProtocolNamesByProtocolName: [String: [String]]

    private let subclassesByClassName: [String: [ClassReference]]

    private let adoptersByProtocolName: [String: [ClassReference]]

    private let refiningProtocolNamesByProtocolName: [String: [String]]

    /// The chain from each superclass the image does not declare, that
    /// superclass first. Classes with the same superclass share one entry.
    private let superclassChainsBeyondImage: [String: [String]]

    // MARK: - Classes

    /// Whether the image declares the class, by a class object or as a class
    /// the host supplied.
    public func containsClass(named className: String) -> Bool {
        classFactsByName[className] != nil
    }

    /// Whether the class object marks a Swift class of the stable ABI. `true`
    /// for a class the host supplied, `false` for one the image does not
    /// declare.
    public func isSwiftStableClass(named className: String) -> Bool {
        classFactsByName[className]?.isSwiftStable ?? false
    }

    /// The name of the class's superclass, whichever image declares it; `nil`
    /// for a root class and for a class the image does not declare.
    public func superclassName(ofClassNamed className: String) -> String? {
        classFactsByName[className]?.superclassName
    }

    /// The names of the protocols the class itself adopts, in declaration
    /// order. What categories add is in
    /// ``categoryAdoptedProtocolNames(ofClassNamed:)`` instead, and
    /// ``adopters(ofProtocolNamed:)`` has both. Empty for a class the image does
    /// not declare.
    public func adoptedProtocolNames(ofClassNamed className: String) -> [String] {
        classFactsByName[className]?.adoptedProtocolNames ?? []
    }

    /// The unique names, `ClassName(CategoryName)`, of the image's categories on
    /// the class, in `__objc_catlist` order: the names
    /// ``ObjCInterfaceIndexer/categoryRecord(forName:)`` knows them by, so one
    /// the class has two categories of is here once.
    ///
    /// The class can be any image's, and goes by the name a standalone file
    /// binds another image's Swift class by, as in
    /// ``categoryAdoptedProtocolNames(ofClassNamed:)``. The linker merges a
    /// category on a class of the same image into the class, so a class of this
    /// image rarely has one.
    public func categoryNames(ofClassNamed className: String) -> [String] {
        categoryNamesByClassName[className] ?? []
    }

    /// The names of the protocols this image's categories make the class adopt,
    /// each once, in the order the image lists the categories and each category
    /// its protocols. One the class adopts itself as well is among them.
    ///
    /// The class can be any image's. A standalone file names another image's
    /// Swift class by the symbol the category is bound to (`_$s…CN`), as it
    /// does in ``adopters(ofProtocolNamed:)``.
    ///
    /// The linker merges a category on a class of the same image into the
    /// class, so its protocols are mostly found in
    /// ``adoptedProtocolNames(ofClassNamed:)`` instead.
    public func categoryAdoptedProtocolNames(ofClassNamed className: String) -> [String] {
        categoryAdoptedProtocolNamesByClassName[className] ?? []
    }

    /// The class's superclasses from the nearest one this image does not
    /// declare up to the root, nearest first. A class whose superclass this
    /// image declares gets the superclasses past the last one it declares.
    /// Empty when the chain ends within the image, and for a class the image
    /// does not declare.
    ///
    /// The first name is the one the subclass records; the names above it are
    /// read off the class objects, so they reach as far as
    /// ``ObjCMetadataSource/objcSuperClass(of:)`` does. For a standalone file
    /// the first name is all there is, and so it is for a superclass only
    /// supplied classes have, since no class object stands behind those.
    public func superclassNamesBeyondImage(ofClassNamed className: String) -> [String] {
        // A damaged binary, or a host's supplied classes, can close a cycle.
        var visitedClassNames: Set<String> = [className]
        var currentClassName = className
        while let superclassName = classFactsByName[currentClassName]?.superclassName {
            if let superclassChain = superclassChainsBeyondImage[superclassName] {
                return superclassChain
            }
            guard visitedClassNames.insert(superclassName).inserted else { return [] }
            currentClassName = superclassName
        }
        return []
    }

    /// The classes of this image whose superclass is `className`, in
    /// ``classNames`` order. The superclass can be any image's.
    public func directSubclasses(ofClassNamed className: String) -> [ClassReference] {
        subclassesByClassName[className] ?? []
    }

    // MARK: - Protocols

    /// The names of the protocols this image's copy of the protocol adopts, in
    /// declaration order; `nil` when the image carries no copy of the protocol.
    public func adoptedProtocolNames(ofProtocolNamed protocolName: String) -> [String]? {
        adoptedProtocolNamesByProtocolName[protocolName]
    }

    /// The classes this image makes adopt the protocol: inline adoptions
    /// first, then those categories add. A category can extend another image's
    /// class, so a class here need not be one of ``classNames``.
    ///
    /// One class appears twice when it adopts the protocol both ways and the
    /// two disagree on ``ClassReference/isSwiftStable``.
    public func adopters(ofProtocolNamed protocolName: String) -> [ClassReference] {
        adoptersByProtocolName[protocolName] ?? []
    }

    /// The names of the protocols this image carries that adopt `protocolName`,
    /// in ``protocolNames`` order.
    public func refiningProtocolNames(ofProtocolNamed protocolName: String) -> [String] {
        refiningProtocolNamesByProtocolName[protocolName] ?? []
    }
}

// MARK: - Builder

extension ObjCRelationshipTable {
    /// Accumulates a table as ``ObjCInterfaceIndexer/prepare()`` walks the
    /// image. Every list keeps the order of the calls, a repeated reference
    /// staying where it first appeared, so the walk records its classes before
    /// its categories.
    struct Builder {
        /// A reference together with the class or protocol it is filed under.
        private struct FiledReference: Hashable {
            let key: String

            let reference: ClassReference
        }

        private let imagePath: String

        private var classNames: [String] = []

        private var classFactsByName: [String: ClassFacts] = [:]

        private var categoryAdopterNames: [String] = []

        private var categoryAdoptedProtocolNamesByClassName: [String: [String]] = [:]

        private var categorizedClassNames: [String] = []

        private var categoryNamesByClassName: [String: [String]] = [:]

        private var protocolNames: [String] = []

        private var adoptedProtocolNamesByProtocolName: [String: [String]] = [:]

        private var subclassesByClassName: [String: [ClassReference]] = [:]

        private var adoptersByProtocolName: [String: [ClassReference]] = [:]

        private var filedSubclasses: Set<FiledReference> = []

        private var filedAdopters: Set<FiledReference> = []

        init(imagePath: String) {
            self.imagePath = imagePath
        }

        /// Records a class the image declares. When the image declares the
        /// name twice, the later class answers for it, as in the indexer's
        /// records, while the subclasses and adopters keep what both say.
        mutating func recordClass(
            named className: String,
            superclassName: String?,
            adoptedProtocolNames: [String],
            isSwiftStable: Bool
        ) {
            let superclassName = superclassName.flatMap { $0.isEmpty ? nil : $0 }
            let previousFacts = classFactsByName.updateValue(
                ClassFacts(superclassName: superclassName, adoptedProtocolNames: adoptedProtocolNames, isSwiftStable: isSwiftStable),
                forKey: className
            )
            if previousFacts == nil {
                classNames.append(className)
            }

            let reference = ClassReference(className: className, imagePath: imagePath, isSwiftStable: isSwiftStable)
            if let superclassName, filedSubclasses.insert(FiledReference(key: superclassName, reference: reference)).inserted {
                subclassesByClassName[superclassName, default: []].append(reference)
            }
            recordAdoptions(of: adoptedProtocolNames, by: reference)
        }

        /// Records a category of the image, `ClassName(CategoryName)`, and what
        /// it adds to the class it extends, whichever image declares that class.
        mutating func recordCategory(
            named uniqueName: String,
            ofClassNamed className: String,
            adoptedProtocolNames: [String],
            isSwiftStable: Bool
        ) {
            if categoryNamesByClassName[className] == nil {
                categorizedClassNames.append(className)
            }
            if categoryNamesByClassName[className]?.contains(uniqueName) != true {
                categoryNamesByClassName[className, default: []].append(uniqueName)
            }
            if !adoptedProtocolNames.isEmpty, categoryAdoptedProtocolNamesByClassName[className] == nil {
                categoryAdopterNames.append(className)
            }
            for protocolName in adoptedProtocolNames
            where categoryAdoptedProtocolNamesByClassName[className]?.contains(protocolName) != true {
                categoryAdoptedProtocolNamesByClassName[className, default: []].append(protocolName)
            }
            recordAdoptions(
                of: adoptedProtocolNames,
                by: ClassReference(className: className, imagePath: imagePath, isSwiftStable: isSwiftStable)
            )
        }

        /// Records the image's copy of a protocol. The last of two copies
        /// answers for the name, as in the indexer's records.
        mutating func recordProtocol(named protocolName: String, adoptedProtocolNames: [String]) {
            if adoptedProtocolNamesByProtocolName.updateValue(adoptedProtocolNames, forKey: protocolName) == nil {
                protocolNames.append(protocolName)
            }
        }

        private mutating func recordAdoptions(of protocolNames: [String], by reference: ClassReference) {
            for protocolName in protocolNames where filedAdopters.insert(FiledReference(key: protocolName, reference: reference)).inserted {
                adoptersByProtocolName[protocolName, default: []].append(reference)
            }
        }

        /// The table of everything recorded.
        ///
        /// - Parameter superclassNames: Reads the names of a class's
        ///   superclasses off its class object, nearest first; empty for a
        ///   class without one. Called for one class per superclass the image
        ///   does not declare, the first in the order recorded.
        func makeTable(readingSuperclassNamesOfClassNamed superclassNames: (String) -> [String]) -> ObjCRelationshipTable {
            var superclassChainsBeyondImage: [String: [String]] = [:]
            for className in classNames {
                guard let superclassName = classFactsByName[className]?.superclassName,
                      classFactsByName[superclassName] == nil,
                      superclassChainsBeyondImage[superclassName] == nil
                else { continue }
                superclassChainsBeyondImage[superclassName] = [superclassName] + superclassNames(className).dropFirst()
            }

            var refiningProtocolNamesByProtocolName: [String: [String]] = [:]
            for protocolName in protocolNames {
                var seenAdoptedProtocolNames: Set<String> = []
                for adoptedProtocolName in adoptedProtocolNamesByProtocolName[protocolName] ?? []
                where seenAdoptedProtocolNames.insert(adoptedProtocolName).inserted {
                    refiningProtocolNamesByProtocolName[adoptedProtocolName, default: []].append(protocolName)
                }
            }

            return ObjCRelationshipTable(
                imagePath: imagePath,
                classNames: classNames,
                protocolNames: protocolNames,
                categoryAdopterNames: categoryAdopterNames,
                categorizedClassNames: categorizedClassNames,
                categoryNamesByClassName: categoryNamesByClassName,
                classFactsByName: classFactsByName,
                categoryAdoptedProtocolNamesByClassName: categoryAdoptedProtocolNamesByClassName,
                adoptedProtocolNamesByProtocolName: adoptedProtocolNamesByProtocolName,
                subclassesByClassName: subclassesByClassName,
                adoptersByProtocolName: adoptersByProtocolName,
                refiningProtocolNamesByProtocolName: refiningProtocolNamesByProtocolName,
                superclassChainsBeyondImage: superclassChainsBeyondImage
            )
        }
    }
}
