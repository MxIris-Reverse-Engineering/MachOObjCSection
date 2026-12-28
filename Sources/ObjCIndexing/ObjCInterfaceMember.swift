import ObjCDeclarationRendering
import ObjCDump
import ObjCMetadataSource

/// A method or property an Objective-C class, protocol or category declares,
/// with the code behind it.
///
/// Read with ``ObjCInterfaceIndexer/members(ofClassNamed:)`` and its
/// siblings. Instance variables are not listed: no code stands behind them.
public struct ObjCInterfaceMember: Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable, Codable, CaseIterable {
        case method, property
    }

    /// One function that implements the member.
    public struct Implementation: Hashable, Sendable {
        public enum Role: String, Hashable, Sendable, Codable, CaseIterable {
            case method, getter, setter
        }

        public let role: Role

        public let selector: String

        /// `-[NSView frame]`; a category's carries the category's name,
        /// `-[NSView(Printing) print:]`.
        public let symbolName: String

        /// The unslid virtual address, the one the interface's IMP comments
        /// print; for an image in a dyld shared cache, the shared region's
        /// start is part of it.
        public let address: UInt64
    }

    /// The key the `AnnotationRegion` of kind `objcMember(_:)` around this
    /// member's text carries while the interface builder marks members.
    /// Unique within the class, protocol or category.
    public let identifier: String

    /// The selector, or the property's name.
    public let name: String

    public let kind: Kind

    public let isClassMember: Bool

    /// One for a method, one per accessor for a property. Empty for a member
    /// the declaration holds no code for: a protocol's requirement, or a
    /// property whose accessors another declaration implements. So is a Swift
    /// class's property whose accessors `@objc(…)` renames, since the compiler
    /// does not write their names beside the property's; the accessors are
    /// members of their own all the same. In a running
    /// process a method is without one as well when its implementation was
    /// swapped for a function of an image loaded below this one, which no
    /// address of this image stands for; the interface prints `<invalid 0x…>`.
    public let implementations: [Implementation]
}

extension ObjCInterfaceIndexer {
    /// The members the class named `name` declares itself, its methods first
    /// and its properties after them, in the metadata's order; `nil` when the
    /// image has no such class. A superclass's members are not among them.
    ///
    /// A class the host supplied (``ObjCSuppliedClass``) answers as a listed
    /// one does.
    public func members(ofClassNamed name: String) -> [ObjCInterfaceMember]? {
        guard let classInfo = ownClassInfo(forName: name) else { return nil }
        return members(
            inDeclarationNamed: classInfo.name,
            methods: classInfo.methods + classInfo.classMethods,
            properties: classInfo.properties + classInfo.classProperties
        )
    }

    /// The members the protocol named `name` declares, the optional ones
    /// after the required ones; `nil` when the image has no such protocol. A
    /// requirement has no implementation.
    public func members(ofProtocolNamed name: String) -> [ObjCInterfaceMember]? {
        guard let protocolInfo = ownProtocolInfo(forName: name) else { return nil }
        return members(
            inDeclarationNamed: protocolInfo.name,
            methods: protocolInfo.methods + protocolInfo.classMethods + protocolInfo.optionalMethods + protocolInfo.optionalClassMethods,
            properties: protocolInfo.properties + protocolInfo.classProperties + protocolInfo.optionalProperties + protocolInfo.optionalClassProperties
        )
    }

    /// The members the category `uniqueName` declares; `nil` when the image
    /// has no such category. `uniqueName` is `ClassName(CategoryName)`.
    public func members(ofCategoryNamed uniqueName: String) -> [ObjCInterfaceMember]? {
        guard let categoryInfo = ownCategoryInfo(forName: uniqueName) else { return nil }
        return members(
            inDeclarationNamed: categoryInfo.uniqueName,
            methods: categoryInfo.methods + categoryInfo.classMethods,
            properties: categoryInfo.properties + categoryInfo.classProperties
        )
    }

    private func members(inDeclarationNamed declarationName: String, methods: [ObjCMethodInfo], properties: [ObjCPropertyInfo]) -> [ObjCInterfaceMember] {
        // Two tables, not one: an instance method and a class method may
        // share a selector (`-[NSObject description]`,
        // `+[NSObject description]`). Of two methods with one selector the
        // last one's address goes to the property, as in the interface.
        var instanceMethodAddresses: [String: UInt64] = [:]
        var classMethodAddresses: [String: UInt64] = [:]
        var numbering = ObjCMemberIdentifierNumbering()
        var members: [ObjCInterfaceMember] = []
        members.reserveCapacity(methods.count + properties.count)

        for method in methods {
            let address = resolvedAddress(ofImplementation: method.imp)
            if let address {
                if method.isClassMethod {
                    classMethodAddresses[method.name] = address
                } else {
                    instanceMethodAddresses[method.name] = address
                }
            }
            members.append(ObjCInterfaceMember(
                identifier: numbering.identifier(ofMethod: method.name, isClassMethod: method.isClassMethod, inDeclarationNamed: declarationName),
                name: method.name,
                kind: .method,
                isClassMember: method.isClassMethod,
                implementations: address.map {
                    [Self.implementation(.method, selector: method.name, isClassMember: method.isClassMethod, inDeclarationNamed: declarationName, address: $0)]
                } ?? []
            ))
        }

        for property in properties {
            let addresses = property.isClassProperty ? classMethodAddresses : instanceMethodAddresses
            let accessors: [(role: ObjCInterfaceMember.Implementation.Role, selector: String)] = [
                (.getter, property.getterSelector),
                (.setter, property.setterSelector),
            ]
            members.append(ObjCInterfaceMember(
                identifier: numbering.identifier(ofProperty: property.name, isClassProperty: property.isClassProperty, inDeclarationNamed: declarationName),
                name: property.name,
                kind: .property,
                isClassMember: property.isClassProperty,
                implementations: accessors.compactMap { accessor in
                    addresses[accessor.selector].map {
                        Self.implementation(accessor.role, selector: accessor.selector, isClassMember: property.isClassProperty, inDeclarationNamed: declarationName, address: $0)
                    }
                }
            ))
        }
        return members
    }

    private static func implementation(
        _ role: ObjCInterfaceMember.Implementation.Role,
        selector: String,
        isClassMember: Bool,
        inDeclarationNamed declarationName: String,
        address: UInt64
    ) -> ObjCInterfaceMember.Implementation {
        ObjCInterfaceMember.Implementation(
            role: role,
            selector: selector,
            symbolName: "\(isClassMember ? "+" : "-")[\(declarationName) \(selector)]",
            address: address
        )
    }
}
