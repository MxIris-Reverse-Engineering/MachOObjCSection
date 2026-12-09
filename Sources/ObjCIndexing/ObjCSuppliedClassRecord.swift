/// What ``ObjCInterfaceIndexer`` keeps of a class the host supplied
/// (``ObjCSuppliedClass``), which has no class object: enough to list it,
/// relate it and read it again from its `class_ro_t`.
///
/// ``ObjCInterfaceIndexer/suppliedClassInfoChain(forName:in:)`` reads the
/// class's members when they are asked for.
public struct ObjCSuppliedClassRecord: Sendable {
    /// The class as the host described it.
    public let suppliedClass: ObjCSuppliedClass

    /// The name of the superclass, as the host gave it.
    public let superclassName: String?

    /// The names of the protocols the class adopts, in declaration order.
    public let adoptedProtocolNames: [String]

    /// The ivars whose offset the image does not record: a generic class's
    /// template leaves every ivar offset for the runtime to fill. Their
    /// `offset` in the class's own `ObjCClassInfo` is 0.
    public let ivarNamesWithUnknownOffset: Set<String>

    init(
        suppliedClass: ObjCSuppliedClass,
        superclassName: String?,
        adoptedProtocolNames: [String],
        ivarNamesWithUnknownOffset: Set<String>
    ) {
        self.suppliedClass = suppliedClass
        self.superclassName = superclassName
        self.adoptedProtocolNames = adoptedProtocolNames
        self.ivarNamesWithUnknownOffset = ivarNamesWithUnknownOffset
    }
}
