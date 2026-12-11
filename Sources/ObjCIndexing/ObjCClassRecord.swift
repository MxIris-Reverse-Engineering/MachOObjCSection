import MachOObjCSection

/// What ``ObjCInterfaceIndexer`` keeps of a class listed in the image: enough
/// to list it, relate it and parse it again.
///
/// The class's members are not here. ``ObjCInterfaceIndexer/classInfoChain(forName:in:)``
/// parses them from `objcClass` when they are asked for, with the options
/// ``ObjCInterfaceIndexer/prepare()`` reads them with.
public struct ObjCClassRecord: @unchecked Sendable {
    /// The class's name, the one it is indexed under.
    public let name: String

    /// The class object the class is read from.
    public let objcClass: any ObjCClassProtocol

    /// The name of the superclass as the class records it, `nil` for a root
    /// class.
    public let superclassName: String?

    /// The names of the protocols the class adopts, in declaration order.
    public let adoptedProtocolNames: [String]

    /// Whether the class object marks a Swift class of the stable ABI.
    public let isSwiftStable: Bool

    init(
        name: String,
        objcClass: any ObjCClassProtocol,
        superclassName: String?,
        adoptedProtocolNames: [String],
        isSwiftStable: Bool
    ) {
        self.name = name
        self.objcClass = objcClass
        self.superclassName = superclassName
        self.adoptedProtocolNames = adoptedProtocolNames
        self.isSwiftStable = isSwiftStable
    }
}
