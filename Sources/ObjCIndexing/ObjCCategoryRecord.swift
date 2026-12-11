import MachOObjCSection

/// What ``ObjCInterfaceIndexer`` keeps of a category in the image: enough to
/// list it, relate it and parse it again.
///
/// ``ObjCInterfaceIndexer/categoryInfo(forName:in:)`` parses the category's
/// members from `objcCategory` when they are asked for.
public struct ObjCCategoryRecord: @unchecked Sendable {
    /// The category's unique name, `ClassName(CategoryName)`, the one it is
    /// indexed under.
    public let uniqueName: String

    /// The category record the category is read from.
    public let objcCategory: any ObjCCategoryProtocol

    /// The name of the class the category extends.
    public let className: String?

    /// The names of the protocols the category adopts, in declaration order.
    public let adoptedProtocolNames: [String]

    /// Whether the category goes under the name of a supplied class whose
    /// stub it points at, rather than under a name read off its class
    /// pointer. Parsing it again has to attribute it the same way.
    let isAttributedToSuppliedClass: Bool

    init(
        uniqueName: String,
        objcCategory: any ObjCCategoryProtocol,
        className: String?,
        adoptedProtocolNames: [String],
        isAttributedToSuppliedClass: Bool
    ) {
        self.uniqueName = uniqueName
        self.objcCategory = objcCategory
        self.className = className
        self.adoptedProtocolNames = adoptedProtocolNames
        self.isAttributedToSuppliedClass = isAttributedToSuppliedClass
    }
}
