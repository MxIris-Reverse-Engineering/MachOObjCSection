import Testing
import Foundation
import MachOKit
import ObjCTypeDecodeKit
@testable import ObjCIndexing

/// Which struct and union definitions the type encodings show to be C++
/// classes: a tag with template arguments, or a virtual table pointer field,
/// anywhere in the definition.
@Suite("C++ records in Objective-C type encodings")
struct CPlusPlusRecordTests {
    // MARK: - Helpers

    private static func decodedType(_ encoding: String) throws -> ObjCType {
        try #require(ObjCTypeDecoder.decode(encoding), "the decoder reads \(encoding)")
    }

    private static func namesCPlusPlusRecord(_ encoding: String) throws -> Bool {
        try decodedType(encoding).namesCPlusPlusRecord
    }

    /// `type` wrapped in a struct `Holder` as its only field.
    private static func holder(of type: ObjCType) -> ObjCType {
        .struct(name: "Holder", fields: [ObjCField(type: type, name: "field")])
    }

    private static let specialization = ObjCType.struct(
        name: "vector<CGRect, std::allocator<CGRect>>",
        fields: [ObjCField(type: .pointer(type: .struct(name: "CGRect", fields: nil)), name: "__begin_")]
    )

    // MARK: - Template Arguments

    @Test("A struct or union whose tag carries template arguments is C++")
    func templateArgumentsInTheTagMakeACPlusPlusRecord() throws {
        #expect(Self.specialization.namesCPlusPlusRecord)
        #expect(ObjCType.struct(name: "vector<CALayer *, std::allocator<CALayer *>>", fields: nil).namesCPlusPlusRecord)
        #expect(ObjCType.union(name: "variant<int, float>", fields: []).namesCPlusPlusRecord)
        #expect(try Self.namesCPlusPlusRecord("{map<NSView *, double, std::less<NSView *>, std::allocator<std::pair<NSView *const, double>>>=}"))
        #expect(try Self.namesCPlusPlusRecord("{vector<CALayer *, std::allocator<CALayer *>>=^@^@}"))
    }

    @Test("A templated record in a field, a pointee, an array element or a modified type makes the record C++")
    func aTemplateRecordInAFieldPointeeOrArrayElementMakesACPlusPlusRecord() {
        #expect(Self.holder(of: Self.specialization).namesCPlusPlusRecord, "a field")
        #expect(Self.holder(of: .pointer(type: Self.specialization)).namesCPlusPlusRecord, "a pointee")
        #expect(Self.holder(of: .array(type: Self.specialization, size: 2)).namesCPlusPlusRecord, "an array element")
        #expect(Self.holder(of: .modified(.const, type: .pointer(type: Self.specialization))).namesCPlusPlusRecord, "a modified type")
        #expect(Self.holder(of: Self.holder(of: Self.specialization)).namesCPlusPlusRecord, "a field of a nested definition")
        #expect(ObjCType.union(name: "Either", fields: [ObjCField(type: Self.specialization)]).namesCPlusPlusRecord, "a union's field")
        #expect(ObjCType.pointer(type: Self.specialization).namesCPlusPlusRecord, "a pointer type itself")
        #expect(ObjCType.struct(name: nil, fields: [ObjCField(type: Self.specialization)]).namesCPlusPlusRecord, "an untagged definition")
    }

    @Test("A field named _vptr$… makes the record C++, wherever it is")
    func aVirtualTablePointerFieldMakesACPlusPlusRecord() throws {
        // `ASTContext::getObjCEncodingForStructureImpl` writes the virtual
        // table pointer of a class with virtual functions first, as
        // `"_vptr$<tag>"^^?`, when it encodes field names.
        let shape = ObjCType.struct(name: "Shape", fields: [
            ObjCField(type: .pointer(type: .pointer(type: .functionPointer)), name: "_vptr$Shape"),
            ObjCField(type: .double, name: "area"),
        ])
        #expect(shape.namesCPlusPlusRecord)
        #expect(try Self.namesCPlusPlusRecord(#"{Shape="_vptr$Shape"^^?"area"d}"#))
        #expect(Self.holder(of: shape).namesCPlusPlusRecord, "a field that is such a class")
        #expect(Self.holder(of: .pointer(type: shape)).namesCPlusPlusRecord, "a pointee that is such a class")
        #expect(ObjCField(type: .pointer(type: .pointer(type: .functionPointer)), name: "_vptr$Shape").namesCPlusPlusRecord)
        #expect(!ObjCField(type: .pointer(type: .pointer(type: .functionPointer)), name: "vptr").namesCPlusPlusRecord)
    }

    @Test("A C struct, and the angle brackets of an object's protocols, are not C++")
    func aCStructIsNotJudgedCPlusPlus() throws {
        #expect(try !Self.namesCPlusPlusRecord("{CGRect={CGPoint=dd}{CGSize=dd}}"))
        #expect(try !Self.namesCPlusPlusRecord(#"{_NSRange="location"Q"length"Q}"#))
        #expect(try !Self.namesCPlusPlusRecord("{nui_size_cache=[4{CGSize=dd}]Q}"))
        #expect(try !Self.namesCPlusPlusRecord("(ArrayUnion=if)"))
        #expect(try !Self.namesCPlusPlusRecord("^{OpaqueTag}"))
        #expect(!ObjCType.struct(name: "Holder", fields: [
            ObjCField(type: .object(name: "<_NUIBoxArrangementContainer>"), name: "container"),
            ObjCField(type: .object(name: "NSView<NSUserInterfaceItemIdentification>"), name: "view"),
        ]).namesCPlusPlusRecord, "an object's protocol list is not a template")
        #expect(try !Self.namesCPlusPlusRecord(#"{Buffer="__begin_"^d"__end_"^d}"#), "libc++'s field names are no evidence")
        #expect(!ObjCType.struct(name: "Empty", fields: nil).namesCPlusPlusRecord)
        #expect(!ObjCType.int.namesCPlusPlusRecord)
    }

    // MARK: - Real Images

    @Test(
        "AppSupportUI's encodings show seven of its structs to be C++",
        .enabled(if: FullDyldCache.host != nil, "needs the running system's dyld cache")
    )
    func appSupportUIHasSevenCPlusPlusStructsByEncoding() async throws {
        let cache = try #require(FullDyldCache.host)
        let image = try #require(cache.machOFiles().first { $0.imagePath.hasSuffix("/AppSupportUI.framework/Versions/A/AppSupportUI") })
        let indexer = ObjCInterfaceIndexer(machO: image, imagePath: image.imagePath)
        try await indexer.prepare()

        let cPlusPlusStructNames = Set(indexer.structNames.filter { indexer.isCPlusPlusStruct(named: $0) })
        #expect(cPlusPlusStructNames == [
            "_NUIBoxArrangement",
            "_NUIFlowArrangement",
            "_NUIGridArrangement",
            "map<NSView *, _NUIContainerViewArrangedSubview, std::less<NSView *>, std::allocator<std::pair<NSView *const, _NUIContainerViewArrangedSubview>>>",
            "map<NSView *, const std::pair<_NSRange, _NSRange>, std::less<NSView *>, std::allocator<std::pair<NSView *const, const std::pair<_NSRange, _NSRange>>>>",
            "map<NSView *, double, std::less<NSView *>, std::allocator<std::pair<NSView *const, double>>>",
            "vector<CALayer *, std::allocator<CALayer *>>",
        ])

        let cStructNames = Set(indexer.structNames).subtracting(cPlusPlusStructNames)
        #expect(cStructNames == [
            "nui_size_cache", "CGPoint", "CGRect", "CGSize", "NSEdgeInsets", "NUIDirectionalEdgeInsets", "_NSRange",
        ])

        #expect(!indexer.isCPlusPlusStruct(named: "NoSuchStruct"), "a name the image has no struct of")
        #expect(!indexer.isCPlusPlusUnion(named: "_NUIGridArrangement"), "a struct's name is no union's")
        #expect(indexer.unionNames.allSatisfy { !indexer.isCPlusPlusUnion(named: $0) })
    }
}
