import ObjCTypeDecodeKit

extension ObjCType {
    /// Whether clang could only have written this type for C++: somewhere in
    /// it — itself, a field, an array element, a pointee, a nested definition —
    /// is a struct or union whose tag carries template arguments, or a field
    /// named `_vptr$…`, the virtual table pointer clang encodes first in a class
    /// with virtual functions. `false` says nothing about the language: a C++
    /// class without either encodes as a C struct would.
    ///
    /// The virtual table pointer is what `ASTContext::getObjCEncodingForStructureImpl`
    /// (clang's `lib/AST/ASTContext.cpp`) writes as `"_vptr$<tag>"^^?` when it
    /// encodes field names, a name clang makes up and C code does not use; a
    /// tag with `<` is a template specialization's name, which C cannot spell.
    var namesCPlusPlusRecord: Bool {
        switch self {
        case .struct(let name, let fields),
             .union(let name, let fields):
            if let name, name.contains("<") {
                return true
            }
            return fields?.contains(where: \.namesCPlusPlusRecord) ?? false
        case .pointer(let type),
             .array(let type, _),
             .modified(_, let type):
            return type.namesCPlusPlusRecord
        default:
            return false
        }
    }
}

extension ObjCField {
    /// Whether this field is a virtual table pointer or its type names a C++
    /// record; see ``ObjCType/namesCPlusPlusRecord``.
    var namesCPlusPlusRecord: Bool {
        if let name, name.hasPrefix("_vptr$") {
            return true
        }
        return type.namesCPlusPlusRecord
    }
}
