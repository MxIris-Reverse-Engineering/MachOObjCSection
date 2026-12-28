import Foundation
import FoundationToolbox
import MachOKit
import MachOKitExtensions
import ObjCMetadataSource
import Semantic
import ObjCDump
import ObjCTypeDecodeKit

/// Everything a render pass needs besides the metadata itself: which switches
/// are on, what to substitute for C primitive types, how to word an ivar-offset
/// comment, and the IMP addresses collected for the type being rendered.
///
/// The ivar-offset comment arrives as a closure rather than as a template
/// object so that this module stays independent of the template engine — see
/// ``ObjCPrimitiveTypePattern`` for the same reasoning.
///
/// The `MachO` parameter is whatever the declaration was read from — a
/// `MachOFile` on disk or a `MachOImage` in this process. It is inferred from
/// the `machO` argument at `init`, so call sites written before this type was
/// generic keep compiling unchanged.
public final class ObjCRenderingContext<MachO: ObjCMetadataSource> {
    /// The Mach-O the declaration was read from; used to resolve IMP addresses.
    public let machO: MachO

    /// Which members to strip and which comments to add.
    public var options: ObjCGenerationOptions

    /// Replacement spellings for C primitive types, e.g. `.double` → `CGFloat`.
    public var cTypeReplacements: [ObjCPrimitiveTypePattern: String]

    /// Builds the ivar-offset comment body from a byte offset. When `nil`,
    /// rendering falls back to `offset: <decimal>`. Not called for an offset
    /// that is unknown (see `ivarNamesWithUnknownOffset`).
    public var ivarOffsetCommentBuilder: (@Sendable (Int) -> String)?

    /// Instance-method IMP addresses, keyed by selector.
    public var methodIMPs: [String: UInt64]

    /// Class-method IMP addresses, keyed by selector.
    public var classMethodIMPs: [String: UInt64]

    /// Decides whether a named struct/union is expanded inline or referenced
    /// by name. The `isStruct` flag distinguishes structs from unions.
    public var isExpandHandler: (_ name: String?, _ isStruct: Bool) -> Bool

    /// Set for a marked rendering: every member and every comment is
    /// rendered, and what the switches in `options` would decide is marked
    /// with `VisibilityRegion`s instead. `options` is then not consulted.
    public var optionalContentMarking: ObjCOptionalContentMarking?

    /// The ivars of the type being rendered whose offset the image does not
    /// record — those of a generic Swift class's template. Their offset
    /// comment reads `offset: unknown` rather than going through
    /// `ivarOffsetCommentBuilder`. So does that of an ivar other than `isa`
    /// whose offset is 0, listed here or not: only the runtime knows it.
    public var ivarNamesWithUnknownOffset: Set<String>

    /// Set to mark every comment the rendering adds with what it is and what
    /// each of its segments is: the comment in an `AnnotationRegion` of its
    /// kind (see the kinds this module adds to `AnnotationRegion.Kind`), each
    /// segment — the `// ` marker, a label, a separator, a value — in an
    /// `AnnotationSegment` of its role.
    ///
    /// The marks are not text. Freezing the rendering and separating them
    /// with `separatingAnnotationRegions()` gives the rendering without them,
    /// span for span, and a table of where each comment and segment lies in
    /// it. Until then the atoms carry the marks in their identifiers and the
    /// comments come in pieces: a rendering with its comment structure marked
    /// is meant to be frozen and separated, not shown as is. The marks compose
    /// with the `VisibilityRegion`s of a marked rendering
    /// (`optionalContentMarking`), separated in either order.
    public var marksCommentStructure: Bool

    /// Set to mark each method, property and instance variable of the class,
    /// protocol or category being rendered — its declaration and the comments
    /// beside it — with an `AnnotationRegion` of kind
    /// `AnnotationRegion.Kind.objcMember(_:)`, which carries the member's key:
    /// `ObjCInterfaceMember.identifier` for a method or a property. A host
    /// finds the text of a member it holds, or the member at a place in the
    /// text, without reading declarations back.
    ///
    /// The marks are not text and compose with the others, as those of
    /// ``marksCommentStructure`` do. The fields of a struct or union are not
    /// members.
    public var marksMembers: Bool

    /// The declaration ``beginMembers(ofDeclarationNamed:)`` named.
    var declarationName = ""
    var memberIdentifierNumbering = ObjCMemberIdentifierNumbering()

    /// What the host knows the header says about how Swift imports the
    /// declaration being rendered and its members, printed as the macros
    /// (`NS_SWIFT_NAME(...)`, `NS_REFINED_FOR_SWIFT`): a member's at the end of
    /// its declaration, a class's or protocol's on a line above it. Empty by
    /// default: a binary keeps no trace of them.
    public var swiftImportNotes: ObjCSwiftImportNotes

    public init(
        machO: MachO,
        options: ObjCGenerationOptions = .default,
        cTypeReplacements: [ObjCPrimitiveTypePattern: String] = [:],
        ivarOffsetCommentBuilder: (@Sendable (Int) -> String)? = nil,
        methodIMPs: [String: UInt64] = [:],
        classMethodIMPs: [String: UInt64] = [:],
        isExpandHandler: @escaping (_ name: String?, _ isStruct: Bool) -> Bool = { _, _ in true },
        optionalContentMarking: ObjCOptionalContentMarking? = nil,
        ivarNamesWithUnknownOffset: Set<String> = [],
        marksCommentStructure: Bool = false,
        marksMembers: Bool = false,
        swiftImportNotes: ObjCSwiftImportNotes = ObjCSwiftImportNotes()
    ) {
        self.machO = machO
        self.options = options
        self.cTypeReplacements = cTypeReplacements
        self.ivarOffsetCommentBuilder = ivarOffsetCommentBuilder
        self.methodIMPs = methodIMPs
        self.classMethodIMPs = classMethodIMPs
        self.isExpandHandler = isExpandHandler
        self.optionalContentMarking = optionalContentMarking
        self.ivarNamesWithUnknownOffset = ivarNamesWithUnknownOffset
        self.marksCommentStructure = marksCommentStructure
        self.marksMembers = marksMembers
        self.swiftImportNotes = swiftImportNotes
    }
}

/// The first line of a rendered declaration on its own, for a renderer that
/// lays out the members itself (the evolution interface in `ObjCInterface`)
/// and must still write the line the declaration renderers below write.
package enum ObjCDeclarationHeader {
    /// `@interface Name : Superclass <Protocol, …>`.
    @SemanticStringBuilder
    package static func classInterface(name: String, superclassName: String?, protocolNames: [String]) -> SemanticString {
        Keyword("@interface")
        Space()
        TypeDeclaration(kind: .class, name)

        if let superclassName {
            " : "
            TypeName(kind: .class, superclassName)
        }

        adoptedProtocols(protocolNames)
    }

    /// `@protocol Name <Protocol, …>`.
    @SemanticStringBuilder
    package static func protocolDeclaration(name: String, protocolNames: [String]) -> SemanticString {
        Keyword("@protocol")
        Space()
        TypeDeclaration(kind: .protocol, name)
        adoptedProtocols(protocolNames)
    }

    /// `@interface ClassName (CategoryName) <Protocol, …>`.
    @SemanticStringBuilder
    package static func categoryInterface(className: String, categoryName: String, protocolNames: [String]) -> SemanticString {
        Keyword("@interface")
        Space()
        TypeName(kind: .class, className)
        Space()
        "(\(categoryName))"
        adoptedProtocols(protocolNames)
    }

    @SemanticStringBuilder
    private static func adoptedProtocols(_ protocolNames: [String]) -> SemanticString {
        Joined(separator: ", ", prefix: " <", suffix: ">") {
            for protocolName in protocolNames {
                TypeName(kind: .protocol, protocolName)
            }
        }
    }
}

extension ObjCClassInfo {
    @SemanticStringBuilder
    public func semanticString<MachO: ObjCMetadataSource>(using context: ObjCRenderingContext<MachO>) -> SemanticString {
        context.beginMembers(ofDeclarationNamed: name)
        context.swiftImportDeclarationAttributes()
        ObjCDeclarationHeader.classInterface(name: name, superclassName: superClassName, protocolNames: protocols.map(\.name))

        Joined {
            MemberList(level: 1) {
                for ivar in ivars {
                    context.member(.ivar, named: ivar.name) { ivar.semanticString(using: context) }
                }
            }
        } prefix: {
            Space()
            "{"
        } suffix: {
            "}"
        }

        BreakLine()

        Joined(suffix: BreakLine()) {
            BlockList {
                for property in classProperties {
                    context.member(.classProperty, named: property.name) { property.semanticString(using: context) }
                }
            }
            BlockList {
                for property in properties {
                    context.member(.property, named: property.name) { property.semanticString(using: context) }
                }
            }
            BlockList {
                for method in classMethods {
                    context.member(.classMethod, named: method.name) { method.semanticString(using: context) }
                }
            }
            BlockList {
                for method in methods {
                    context.member(.method, named: method.name) { method.semanticString(using: context) }
                }
            }
        }

        Keyword("@end")
    }
}

extension ObjCProtocolInfo {
    @SemanticStringBuilder
    public func semanticString<MachO: ObjCMetadataSource>(using context: ObjCRenderingContext<MachO>) -> SemanticString {
        context.beginMembers(ofDeclarationNamed: name)
        context.swiftImportDeclarationAttributes()
        ObjCDeclarationHeader.protocolDeclaration(name: name, protocolNames: protocols.map(\.name))

        BreakLine()

        Joined(separator: BreakLine(), prefix: BreakLine(), suffix: BreakLine()) {
            Joined {
                BlockList {
                    for property in classProperties {
                        context.member(.classProperty, named: property.name) { property.semanticString(using: context) }
                    }
                }
                BlockList {
                    for property in properties {
                        context.member(.property, named: property.name) { property.semanticString(using: context) }
                    }
                }
                BlockList {
                    for method in classMethods {
                        context.member(.classMethod, named: method.name) { method.semanticString(using: context) }
                    }
                }
                BlockList {
                    for method in methods {
                        context.member(.method, named: method.name) { method.semanticString(using: context) }
                    }
                }
            } prefix: {
                Keyword("@required")
                BreakLine()
            }

            Joined {
                BlockList {
                    for property in optionalClassProperties {
                        context.member(.classProperty, named: property.name) { property.semanticString(using: context) }
                    }
                }
                BlockList {
                    for property in optionalProperties {
                        context.member(.property, named: property.name) { property.semanticString(using: context) }
                    }
                }
                BlockList {
                    for method in optionalClassMethods {
                        context.member(.classMethod, named: method.name) { method.semanticString(using: context) }
                    }
                }
                BlockList {
                    for method in optionalMethods {
                        context.member(.method, named: method.name) { method.semanticString(using: context) }
                    }
                }
            } prefix: {
                Keyword("@optional")
                BreakLine()
            }
        }

        Keyword("@end")
    }
}

extension ObjCCategoryInfo {
    @SemanticStringBuilder
    public func semanticString<MachO: ObjCMetadataSource>(using context: ObjCRenderingContext<MachO>) -> SemanticString {
        context.beginMembers(ofDeclarationNamed: uniqueName)
        ObjCDeclarationHeader.categoryInterface(className: className, categoryName: name, protocolNames: protocols.map(\.name))

        BreakLine()

        Joined(suffix: BreakLine()) {
            BlockList {
                for property in classProperties {
                    context.member(.classProperty, named: property.name) { property.semanticString(using: context) }
                }
            }

            BlockList {
                for property in properties {
                    context.member(.property, named: property.name) { property.semanticString(using: context) }
                }
            }

            BlockList {
                for method in classMethods {
                    context.member(.classMethod, named: method.name) { method.semanticString(using: context) }
                }
            }

            BlockList {
                for method in methods {
                    context.member(.method, named: method.name) { method.semanticString(using: context) }
                }
            }
        }

        Keyword("@end")
    }
}

extension ObjCIvarInfo {
    @SemanticStringBuilder
    package func semanticString<MachO: ObjCMetadataSource>(using context: ObjCRenderingContext<MachO>) -> SemanticString {
        if let type, case .bitField(let width) = type {
            ObjCField(type: .int, name: name, bitWidth: width)
                .semanticString(fallbackName: name, context: context)
        } else {
            // `c` is how `BOOL` encodes where it is a `signed char`, so it
            // prints as `BOOL`, as class-dump prints it. `C` is `unsigned
            // char`, which `BOOL` never is, and prints as what it is below.
            if type == .char {
                Keyword("BOOL")
                Space()
                Variable(name)
                ";"
            } else {
                if let type {
                    let (elementType, dimensions) = type.arrayElementTypeAndDimensions
                    let renderedType = elementType.semanticDecoded(context: context)
                    renderedType
                    if renderedType.string.last != "*" {
                        Space()
                    }
                    Variable(name)
                    arrayDimensions(dimensions)
                    ";"
                } else {
                    UnknownError()
                    Space()
                    Variable(name)
                    ";"
                }
            }
        }

        context.optionalContent(.addIvarOffsetComments) {
            Space()
            if isOffsetUnknown(in: context) {
                context.comment(.unknownIvarOffset)
            } else if let ivarOffsetCommentBuilder = context.ivarOffsetCommentBuilder {
                context.comment(.ivarOffset(wordedByHost: ivarOffsetCommentBuilder(offset)))
            } else {
                context.comment(.ivarOffset(offset))
            }
        }
    }
}

extension ObjCIvarInfo {
    /// Whether the image does not say where the ivar lies: the host says so, or
    /// the offset is 0, which is where `isa` lies and no other ivar. A Swift field
    /// behind one whose size another module may change reads so until the runtime
    /// lays its class out.
    fileprivate func isOffsetUnknown<MachO: ObjCMetadataSource>(in context: ObjCRenderingContext<MachO>) -> Bool {
        context.ivarNamesWithUnknownOffset.contains(name) || (offset == 0 && name != "isa")
    }
}

extension ObjCPropertyInfo {
    @SemanticStringBuilder
    package func semanticString<MachO: ObjCMetadataSource>(using context: ObjCRenderingContext<MachO>) -> SemanticString {
        Keyword("@property")

        Joined(separator: ", ", prefix: " (", suffix: ")") {
            if attributes.contains(.nonatomic) {
                Keyword("nonatomic")
            }

            if attributes.contains(.weak) {
                Keyword("weak")
            }

            if attributes.contains(.copy) {
                Keyword("copy")
            }

            if attributes.contains(.retain) {
                Keyword("strong")
            }

            if isClassProperty {
                Keyword("class")
            }

            if let getter = attributes.compactMap(\.getter).first {
                Group {
                    Keyword("getter")
                    "="
                    getter
                }
            }

            if let setter = attributes.compactMap(\.setter).first {
                Group {
                    Keyword("setter")
                    "="
                    setter
                }
            }

            if attributes.contains(.readonly) {
                Keyword("readonly")
            }
        }

        Space()

        let typeString = attributes.compactMap(\.type).first?.semanticDecodedForArgument(context: context)

        if let typeString {
            typeString
            if typeString.string.last != "*" {
                Space()
            }
        } else {
            UnknownError()
            Space()
        }

        MemberDeclaration(name)
        context.swiftImportAttributes(of: .property(name: name, isClassProperty: isClassProperty))
        ";"

        context.optionalContent(.addPropertyAttributesComments) {
            Joined(separator: " ", prefix: " ") {
                if attributes.contains(.dynamic) {
                    context.comment(.propertyDynamic(propertyName: name))
                }

                if let ivar {
                    context.comment(.propertySynthesis(propertyName: name, ivarName: ivar))
                }
            }
        }

        context.optionalContent(.addPropertyAccessorAddressComments) {
            let imps = isClassProperty ? context.classMethodIMPs : context.methodIMPs

            Joined(separator: " ", prefix: " ") {
                if let getterIMP = imps[getterSelector] {
                    context.comment(context.machO.impAddressComment(label: "getter IMP", rawValue: getterIMP))
                }
                if let setterIMP = imps[setterSelector] {
                    context.comment(context.machO.impAddressComment(label: "setter IMP", rawValue: setterIMP))
                }
            }
        }
    }
}

extension ObjCMethodInfo {
    @SemanticStringBuilder
    package func semanticString<MachO: ObjCMetadataSource>(using context: ObjCRenderingContext<MachO>) -> SemanticString {
        if isClassMethod {
            "+"
        } else {
            "-"
        }

        Space()

        "("
        if let returnType = type?.returnType {
            returnType.semanticDecodedForArgument(context: context)
        } else {
            UnknownError()
        }
        ")"

        let numberOfArguments = name.filter { $0 == ":" }.count

        if numberOfArguments == 0 {
            FunctionDeclaration(name)
        } else {
            // One label per colon, an empty one included: `add::` takes two
            // arguments, the second unlabeled. Splitting the empty pieces away
            // dropped an argument for each unlabeled one.
            let labels = name
                .split(separator: ":", omittingEmptySubsequences: false)
                .prefix(numberOfArguments)
            let argumentInfos = type?.argumentInfos ?? []

            for (index, label) in labels.enumerated() {
                if index > 0 {
                    Space()
                }
                let labelString = String(label)
                FunctionDeclaration(labelString)
                ":"
                "("
                if index < argumentInfos.count {
                    argumentInfos[index].type.semanticDecodedForArgument(context: context)
                } else {
                    UnknownError()
                }
                ")"
                Argument(NamingIntelligent.parameterName(from: labelString))
            }
        }

        context.swiftImportAttributes(of: .method(selector: name, isClassMethod: isClassMethod))
        ";"
        
        context.optionalContent(.addMethodIMPAddressComments) {
            Space()
            context.comment(context.machO.impAddressComment(label: "IMP", rawValue: imp))
        }
    }
}

extension ObjCField {
    @SemanticStringBuilder
    public func semanticString<MachO: ObjCMetadataSource>(fallbackName: String, level: Int = 1, context: ObjCRenderingContext<MachO>) -> SemanticString {
        let (elementType, dimensions) = type.arrayElementTypeAndDimensions
        elementType.semanticDecoded(level: level, context: context)
        Space()
        Variable(name ?? fallbackName)
        arrayDimensions(dimensions)
        if let bitWidth {
            " : "
            Numeric(bitWidth)
        }
        ";"
    }
}

extension ObjCModifier {
    @SemanticStringBuilder
    func semanticDecoded(level: Int = 1) -> SemanticString {
        switch self {
        case .complex:
            Keyword("_Complex")
        case .atomic:
            Keyword("_Atomic")
        case .const:
            Keyword("const")
        case .in:
            Keyword("in")
        case .inout:
            Keyword("inout")
        case .out:
            Keyword("out")
        case .bycopy:
            Keyword("bycopy")
        case .byref:
            Keyword("byref")
        case .oneway:
            Keyword("oneway")
        case .register:
            Keyword("register")
        }
    }
}

extension ObjCType {
    /// The type under every array dimension of this one, and those dimensions
    /// outermost first — the order C writes them after the declared name:
    /// `int grid[8][4]`, encoded `[8[4i]]`, is eight arrays of four ints.
    ///
    /// Each declaration splits its type this way and writes the dimensions
    /// itself. Handing them on through the rendering context instead left a
    /// struct field's dimension unwritten, for the next ivar to pick up.
    var arrayElementTypeAndDimensions: (elementType: ObjCType, dimensions: [Int?]) {
        var elementType = self
        var dimensions: [Int?] = []
        while case .array(let innerType, let size) = elementType {
            dimensions.append(size)
            elementType = innerType
        }
        return (elementType, dimensions)
    }
}

/// `[8][4]` for the dimensions `[8, 4]`; one of unknown size is `[]`.
@SemanticStringBuilder
func arrayDimensions(_ dimensions: [Int?]) -> SemanticString {
    for dimension in dimensions {
        "["
        if let dimension {
            Numeric(dimension)
        }
        "]"
    }
}

extension ObjCType {
    @SemanticStringBuilder
    func semanticDecodedForArgument<MachO: ObjCMetadataSource>(context: ObjCRenderingContext<MachO>) -> SemanticString {
        switch self {
        case .struct(let name, let fields),
             .union(let name, let fields):
            Keyword(isStruct ? "struct" : "union")
            if let name {
                Space()
                TypeName(kind: isStruct ? .struct : .other, name)
            }

            if context.isExpandHandler(name, isStruct) {
                Joined {
                    if let fields {
                        Joined(separator: " ") {
                            for (index, field) in fields.enumerated() {
                                let (elementType, dimensions) = field.type.arrayElementTypeAndDimensions
                                Group {
                                    elementType.semanticDecodedForArgument(context: context)
                                    Space()
                                    Variable(field.name ?? "x\(index)")
                                    arrayDimensions(dimensions)
                                    if let bitWidth = field.bitWidth {
                                        " : "
                                        Numeric(bitWidth)
                                    }
                                    ";"
                                }
                            }
                        }
                    }
                } prefix: {
                    " { "
                } suffix: {
                    " }"
                }
            }
        case .char:
            Keyword("BOOL")
        case .pointer(let type):
            type.semanticDecodedForArgument(context: context)
            Space()
            "*"
        case .modified(let modifier, let type):
            modifier.semanticDecoded(level: 0)
            Space()
            type.semanticDecodedForArgument(context: context)
        default:
            semanticDecoded(level: 0, context: context)
        }
    }

    @SemanticStringBuilder
    func semanticDecoded<MachO: ObjCMetadataSource>(level: Int = 1, context: ObjCRenderingContext<MachO>) -> SemanticString {
        switch self {
        case .class:
            TypeName(kind: .class, "Class")
        case .selector:
            Keyword("SEL")
        case .char:
            if let replacement = context.cTypeReplacements[.char] { TypeName(kind: .other, replacement) } else { Keyword("char") }
        case .uchar:
            if let replacement = context.cTypeReplacements[.uchar] {
                TypeName(kind: .other, replacement)
            } else {
                Joined(separator: Space()) {
                    Keyword("unsigned")
                    Keyword("char")
                }
            }
        case .short:
            if let replacement = context.cTypeReplacements[.short] { TypeName(kind: .other, replacement) } else { Keyword("short") }
        case .ushort:
            if let replacement = context.cTypeReplacements[.ushort] {
                TypeName(kind: .other, replacement)
            } else {
                Joined(separator: Space()) {
                    Keyword("unsigned")
                    Keyword("short")
                }
            }
        case .int:
            if let replacement = context.cTypeReplacements[.int] { TypeName(kind: .other, replacement) } else { Keyword("int") }
        case .uint:
            if let replacement = context.cTypeReplacements[.uint] {
                TypeName(kind: .other, replacement)
            } else {
                Joined(separator: Space()) {
                    Keyword("unsigned")
                    Keyword("int")
                }
            }
        case .long:
            if let replacement = context.cTypeReplacements[.long] { TypeName(kind: .other, replacement) } else { Keyword("long") }
        case .ulong:
            if let replacement = context.cTypeReplacements[.ulong] {
                TypeName(kind: .other, replacement)
            } else {
                Joined(separator: Space()) {
                    Keyword("unsigned")
                    Keyword("long")
                }
            }
        case .longLong:
            if let replacement = context.cTypeReplacements[.longLong] {
                TypeName(kind: .other, replacement)
            } else {
                Joined(separator: Space()) {
                    Keyword("long")
                    Keyword("long")
                }
            }
        case .ulongLong:
            if let replacement = context.cTypeReplacements[.ulongLong] {
                TypeName(kind: .other, replacement)
            } else {
                Joined(separator: Space()) {
                    Keyword("unsigned")
                    Keyword("long")
                    Keyword("long")
                }
            }
        case .int128:
            TypeName(kind: .other, "__int128_t")
        case .uint128:
            TypeName(kind: .other, "__uint128_t")
        case .float:
            if let replacement = context.cTypeReplacements[.float] { TypeName(kind: .other, replacement) } else { Keyword("float") }
        case .double:
            if let replacement = context.cTypeReplacements[.double] { TypeName(kind: .other, replacement) } else { Keyword("double") }
        case .longDouble:
            if let replacement = context.cTypeReplacements[.longDouble] {
                TypeName(kind: .other, replacement)
            } else {
                Joined(separator: Space()) {
                    Keyword("long")
                    Keyword("double")
                }
            }
        case .bool:
            Keyword("BOOL")
        case .void:
            Keyword("void")
        case .unknown:
            UnknownError()
        case .charPtr:
            Keyword("char")
            Space()
            "*"
        case .atom:
            Keyword("atom")
        case .object(let name):
            if let name {
                // eg. id<NSObject>
                if name.first == "<" && name.last == ">" {
                    let components = name.components(separatedBy: "><")
                    Keyword("id")
                    if components.count > 1 {
                        Joined(separator: ", ", prefix: "<", suffix: ">") {
                            for (offset, component) in components.offsetEnumerated() {
                                if offset.isStart {
                                    TypeName(kind: .protocol, String(component.dropFirst(1)))
                                } else if offset.isEnd {
                                    TypeName(kind: .protocol, String(component.dropLast(1)))
                                } else {
                                    TypeName(kind: .protocol, String(component))
                                }
                            }
                        }
                    } else {
                        "<"
                        TypeName(kind: .protocol, String(name.dropFirst(1).dropLast(1)))
                        ">"
                    }
                } else {
                    // eg. NSObject<NSCopying, NSCoding, ...>, encoded
                    // `NSObject<NSCopying><NSCoding>`. A name read out of a
                    // damaged binary can hold a `>` before its first `<`: it
                    // is no protocol list then, and prints as the name it is.
                    if let protocolPrefixIndex = name.firstIndex(of: "<"),
                       let protocolSuffixIndex = name.lastIndex(of: ">"),
                       protocolPrefixIndex < protocolSuffixIndex {
                        let protocolStartIndex = name.index(after: protocolPrefixIndex)
                        // Between the first `<` and the last `>`, so the
                        // protocols are what the inner `><` separate.
                        let protocols = name[protocolStartIndex..<protocolSuffixIndex].components(separatedBy: "><")
                        TypeName(kind: .class, String(name[name.startIndex..<protocolPrefixIndex]))
                        Joined(separator: ", ", prefix: "<", suffix: ">") {
                            for protocolName in protocols {
                                TypeName(kind: .protocol, protocolName)
                            }
                        }
                        Space()
                        "*"
                    } else {
                        TypeName(kind: .class, name)
                        Space()
                        "*"
                    }
                }
            } else {
                Keyword("id")
            }
        case .block(let ret, let args):
            if let ret, let args {
                ret.semanticDecoded(level: level, context: context)
                " (^)("
                Joined(separator: ", ") {
                    for arg in args {
                        arg.semanticDecoded(level: level, context: context)
                    }
                }
                ")"
            } else {
                Keyword("id")
                Space()
                context.comment(.typeNote("block"))
            }
        case .functionPointer:
            Keyword("void")
            Space()
            "*"
            Space()
            context.comment(.typeNote("function pointer"))
        case .array:
            // Declarations write the dimensions after the name they declare
            // (see `arrayElementTypeAndDimensions`); an array reached here has
            // no name to follow, as the pointee of a pointer, so its dimensions
            // follow the element type.
            let (elementType, dimensions) = arrayElementTypeAndDimensions
            elementType.semanticDecoded(level: level, context: context)
            arrayDimensions(dimensions)
        case .pointer(let type):
            type.semanticDecoded(level: level, context: context)
            Space()
            "*"
        case .bitField(let width):
            Keyword("int")
            Space()
            Variable("x")
            " : "
            Numeric(width)
        case .struct(let name, let fields),
             .union(let name, let fields):
            Keyword(isStruct ? "struct" : "union")
            if let name {
                Space()
                TypeName(kind: isStruct ? .struct : .other, name)
            }
            if context.isExpandHandler(name, isStruct) {
                Joined {
                    if let fields {
                        MemberList(level: level + 1) {
                            for (index, field) in fields.enumerated() {
                                field.semanticString(fallbackName: "x\(index)", level: level + 1, context: context)
                            }
                        }
                    }
                } prefix: {
                    " {"
                } suffix: {
                    Indent(level: level)
                    "}"
                }.if(fields != nil || name == nil)
            }
        case .modified(let modifier, let type):
            modifier.semanticDecoded(level: level)
            Space()
            type.semanticDecoded(level: level, context: context)
        case .other(let string):
            string
        }
    }
}

// MARK: - Naming Intelligent

/// A utility for intelligently guessing parameter names from Objective-C method labels.
///
/// Examples:
/// - `initWithTitle` -> `title`
/// - `objectForKey` -> `key`
/// - `valueAtIndex` -> `index`
/// - `setFrame` -> `frame`
/// - `setMaximumNumberOfLines` -> `lines`
/// - `name` -> `name`
private enum NamingIntelligent {
    /// Common prepositions used in Objective-C method names (lowercase).
    /// Ordered by length (longest first) to match longer prepositions before shorter ones.
    private static let prepositions: [String] = [
        "withcontentsof",
        "byappending",
        "byreplacing",
        "fromstring",
        "tostring",
        "containing",
        "including",
        "excluding",
        "replacing",
        "returning",
        "matching",
        "starting",
        "between",
        "through",
        "without",
        "within",
        "during",
        "before",
        "behind",
        "except",
        "under",
        "using",
        "after",
        "about",
        "above",
        "along",
        "among",
        "below",
        "named",
        "called",
        "having",
        "where",
        "until",
        "since",
        "with",
        "from",
        "into",
        "onto",
        "upon",
        "over",
        "like",
        "near",
        "past",
        "for",
        "and",
        "but",
        "nor",
        "yet",
        "via",
        "per",
        "at",
        "by",
        "in",
        "of",
        "on",
        "to",
        "as",
    ]

    /// Prefixes that should be stripped before looking for prepositions.
    private static let prefixes: [String] = [
        "_set",
        "_get",
        "set",
        "get",
    ]

    /// Guesses a parameter name from an Objective-C method label.
    ///
    /// - Parameter label: The method label (e.g., "initWithTitle", "objectForKey")
    /// - Returns: The guessed parameter name (e.g., "title", "key")
    static func parameterName(from label: String) -> String {
        guard !label.isEmpty else { return "arg" }

        var workingLabel = label
        let lowercasedLabel = label.lowercased()

        // First, strip known prefixes like set/get
        for prefix in prefixes {
            if lowercasedLabel.hasPrefix(prefix) && label.count > prefix.count {
                let afterPrefix = label.index(label.startIndex, offsetBy: prefix.count)
                // Make sure the next character is uppercase (word boundary)
                if label[afterPrefix].isUppercase {
                    workingLabel = String(label[afterPrefix...])
                    break
                }
            }
        }

        // Now search for prepositions from the beginning, find the LAST match
        let lowercasedWorking = workingLabel.lowercased()
        var lastMatchEnd: String.Index?

        for preposition in prepositions {
            // Search for all occurrences from the beginning
            var searchStart = lowercasedWorking.startIndex
            while let range = lowercasedWorking.range(of: preposition, range: searchStart ..< lowercasedWorking.endIndex) {
                // Calculate the corresponding range in the working label
                let startDistance = lowercasedWorking.distance(from: lowercasedWorking.startIndex, to: range.lowerBound)
                let endDistance = lowercasedWorking.distance(from: lowercasedWorking.startIndex, to: range.upperBound)
                let originalStart = workingLabel.index(workingLabel.startIndex, offsetBy: startDistance)
                let originalEnd = workingLabel.index(workingLabel.startIndex, offsetBy: endDistance)

                // Check word boundary for camelCase:
                // 1. The preposition must start with uppercase (e.g., "With" in "initWithTitle")
                // 2. After: must be uppercase letter (the next word starts)
                let prepositionStartChar = workingLabel[originalStart]
                let startsWithUppercase = prepositionStartChar.isUppercase

                let hasValidEnd: Bool
                if originalEnd >= workingLabel.endIndex {
                    // Preposition at the end of the label is not valid
                    hasValidEnd = false
                } else {
                    let nextChar = workingLabel[originalEnd]
                    hasValidEnd = nextChar.isUppercase
                }

                if startsWithUppercase && hasValidEnd {
                    // Use the last (rightmost) preposition match
                    if lastMatchEnd == nil || originalEnd > lastMatchEnd! {
                        lastMatchEnd = originalEnd
                    }
                }

                // Move search start forward
                searchStart = range.upperBound
            }
        }

        // Extract the part after the last preposition
        if let end = lastMatchEnd {
            let afterPreposition = String(workingLabel[end...])
            if !afterPreposition.isEmpty {
                return afterPreposition.box.lowercasedFirst()
            }
        }

        // No preposition found, use the working label
        return workingLabel.box.lowercasedFirst()
    }
}
