import Semantic

extension AnnotationRegion.Kind {
    private static let objcMemberPrefix = "objcMember."

    /// One method, property or instance variable of a class, protocol or
    /// category: its declaration and the comments beside it, marked when
    /// ``ObjCRenderingContext/marksMembers`` is on.
    ///
    /// One kind per member (`objcMember.-[NSView frame]`), so a host goes from
    /// a member (`ObjCInterfaceMember.identifier`) to its text by comparing
    /// kinds, and back through ``objcMemberIdentifier``. Not a comment: a host
    /// drawing annotation regions as comments leaves these out.
    ///
    /// Not named `member`: MachOSwiftSection marks a Swift declaration's
    /// members with a kind of that name, and a host imports both.
    ///
    /// `identifier` must not contain control characters.
    public static func objcMember(_ identifier: String) -> Self {
        Self(objcMemberPrefix + identifier)
    }

    /// The identifier of an ``objcMember(_:)`` kind; `nil` for any other kind.
    public var objcMemberIdentifier: String? {
        rawValue.hasPrefix(Self.objcMemberPrefix) ? String(rawValue.dropFirst(Self.objcMemberPrefix.count)) : nil
    }
}

extension ObjCRenderingContext {
    /// Starts rendering the members of the class, protocol or category named
    /// `name`, whose name each member's key carries.
    func beginMembers(ofDeclarationNamed name: String) {
        declarationName = name
        memberIdentifierNumbering = ObjCMemberIdentifierNumbering()
    }

    /// `content`, one member's declaration and comments, in a region named
    /// after the member when marking members. The strip switches remove every
    /// member of a name together, so numbering what is left gives a member
    /// the key it has among all of them. A key with a control character,
    /// which a region cannot carry, leaves its member unmarked.
    func memberRegion(_ kind: ObjCOptionalContentMarking.MemberKind, named name: String, content: SemanticString) -> SemanticString {
        guard marksMembers, !content.isEmpty else { return content }
        let identifier = switch kind {
        case .ivar: memberIdentifierNumbering.identifier(ofInstanceVariable: name, inDeclarationNamed: declarationName)
        case .classProperty, .property: memberIdentifierNumbering.identifier(ofProperty: name, isClassProperty: kind == .classProperty, inDeclarationNamed: declarationName)
        case .classMethod, .method: memberIdentifierNumbering.identifier(ofMethod: name, isClassMethod: kind == .classMethod, inDeclarationNamed: declarationName)
        }
        guard !identifier.unicodeScalars.contains(where: { $0.value < 0x20 }) else { return content }
        return SemanticString(AnnotationRegion(.objcMember(identifier), content: content))
    }
}
