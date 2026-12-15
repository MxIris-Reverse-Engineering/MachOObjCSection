import Testing
import Foundation
import MachOKit
import ObjCTypeDecodeKit
@testable import ObjCIndexing

/// The field names `ObjCFieldNameIndex` collects from instance variable type
/// encodings and gives back for a definition of the same tag and layout.
@Suite("Field names of C structs and unions from instance variables")
struct ObjCFieldNameIndexTests {
    // MARK: - Helpers

    private static func decodedType(_ encoding: String) throws -> ObjCType {
        try #require(ObjCTypeDecoder.decode(encoding), "the decoder reads \(encoding)")
    }

    private static func index(harvesting encodings: [String]) -> ObjCFieldNameIndex {
        var index = ObjCFieldNameIndex()
        for encoding in encodings {
            index.harvestInstanceVariable(encoding: encoding)
        }
        return index
    }

    /// The names of `type`'s fields as the index gives them back, `nil` when
    /// it gives nothing back.
    private static func fieldNames(for encoding: String, in index: ObjCFieldNameIndex) throws -> [String?]? {
        try index.namedFields(for: decodedType(encoding))?.map(\.name)
    }

    /// The tags of every definition the index holds, as `struct X` / `union X`.
    private static func harvestedTags(in index: ObjCFieldNameIndex) -> Set<String> {
        Set(index.occurrenceCountsByRecord.keys.map { ($0.isUnion ? "union " : "struct ") + $0.tag })
    }

    // MARK: - Harvesting

    @Test("A struct an instance variable names is collected under its tag")
    func harvestsNamedStructFromInstanceVariableEncoding() throws {
        let index = Self.index(harvesting: [#"{CGPoint="x"d"y"d}"#])

        #expect(!index.isEmpty)
        #expect(try Self.fieldNames(for: "{CGPoint=dd}", in: index) == ["x", "y"])
        #expect(try index.namedFields(for: Self.decodedType("{CGPoint=dd}"))?.map(\.type) == [.double, .double])
    }

    @Test("Definitions nested in fields, array elements, pointees and modified types are collected")
    func harvestsDefinitionsNestedInFieldsArraysAndPointees() throws {
        let index = Self.index(harvesting: [
            #"{Outer="inner"{Inner="value"i}"elements"[2{Element="real"d}]"pointee"^{Pointee="count"q}}"#,
            #"r^{ConstPointee="flag"c}"#,
            #"[4(ArrayUnion="integer"i"real"f)]"#,
        ])

        #expect(Self.harvestedTags(in: index) == [
            "struct Outer", "struct Inner", "struct Element", "struct Pointee", "struct ConstPointee", "union ArrayUnion",
        ])
        #expect(try Self.fieldNames(for: "{Inner=i}", in: index) == ["value"])
        #expect(try Self.fieldNames(for: "{Element=d}", in: index) == ["real"])
        #expect(try Self.fieldNames(for: "{Pointee=q}", in: index) == ["count"])
        #expect(try Self.fieldNames(for: "{ConstPointee=c}", in: index) == ["flag"])
        #expect(try Self.fieldNames(for: "(ArrayUnion=if)", in: index) == ["integer", "real"])
        #expect(try Self.fieldNames(for: "{Outer={Inner=i}[2{Element=d}]^{Pointee}}", in: index) == ["inner", "elements", "pointee"])
    }

    @Test("A definition with an unnamed field, without a tag or without fields is not collected")
    func skipsDefinitionsWithAnUnnamedFieldOrNoTag() throws {
        var index = Self.index(harvesting: [
            #"{?="val"[8I]}"#,
            "{Unnamed=dd}",
            "{Empty=}",
            "{OnlyTag}",
        ])
        index.harvestInstanceVariable(type: .struct(name: "Partial", fields: [
            ObjCField(type: .int, name: "named"),
            ObjCField(type: .int),
        ]))

        #expect(index.isEmpty)
        #expect(try Self.fieldNames(for: "{Partial=ii}", in: index) == nil)
        #expect(try Self.fieldNames(for: "{Unnamed=dd}", in: index) == nil)
        #expect(try index.namedFields(for: Self.decodedType("{?=[8I]}")) == nil)
    }

    // MARK: - Layout

    @Test("Object class names and block signatures are not part of the layout")
    func namedFieldsIgnoresObjectClassNamesAndBlockSignatures() throws {
        let index = Self.index(harvesting: [#"{Holder="object"@"NSString""handler"@?<v@?@>}"#])

        let fields = try #require(try index.namedFields(for: Self.decodedType("{Holder=@@?}")))
        #expect(fields.map(\.name) == ["object", "handler"])
        #expect(fields.first?.type == .object(name: "NSString"), "the class name comes along with the names")
    }

    @Test("A pointee struct counts by its tag alone")
    func namedFieldsIgnoresTheFieldsOfAPointeeStruct() throws {
        let index = Self.index(harvesting: [#"{Node="next"^{Node="next"^{Node}"value"i}"value"i}"#])

        #expect(try Self.fieldNames(for: "{Node=^{Node}i}", in: index) == ["next", "value"])
        #expect(try Self.fieldNames(for: "{Node=^{Node=^{Node}i}i}", in: index) == ["next", "value"])
        #expect(try Self.fieldNames(for: "{Node=^{Other}i}", in: index) == nil)
    }

    @Test("A definition of another layout, kind or bit width gets nothing")
    func namedFieldsReturnsNilForADifferentLayout() throws {
        let index = Self.index(harvesting: [
            #"{CGPoint="x"d"y"d}"#,
            #"{Buffer="bytes"[4C]}"#,
            #"{Mixed="flag"b1"count"i}"#,
        ])

        #expect(try Self.fieldNames(for: "{CGPoint=ff}", in: index) == nil)
        #expect(try Self.fieldNames(for: "{CGPoint=ddd}", in: index) == nil)
        #expect(try Self.fieldNames(for: "(CGPoint=dd)", in: index) == nil, "a union is not the struct of its tag")
        #expect(try Self.fieldNames(for: "{Buffer=[8C]}", in: index) == nil, "the array size counts")
        #expect(try Self.fieldNames(for: "{Mixed=b2i}", in: index) == nil, "the bit width counts")
        #expect(try Self.fieldNames(for: "{Mixed=b1i}", in: index) == ["flag", "count"])
        #expect(try Self.fieldNames(for: "{CGSize=dd}", in: index) == nil)
    }

    @Test("Two sets of names for one tag and layout give nothing")
    func namedFieldsReturnsNilWhenTwoNameSetsShareALayout() throws {
        let index = Self.index(harvesting: [
            #"{unfair_lock="m_lock"{os_unfair_lock_s="_os_unfair_lock_opaque"I}}"#,
            #"{unfair_lock="m_lock"{os_unfair_lock_s="_os_unfair_lock_opaque"I}}"#,
            #"{unfair_lock="_lock"{os_unfair_lock_s="_os_unfair_lock_opaque"I}}"#,
        ])

        #expect(try Self.fieldNames(for: "{unfair_lock={os_unfair_lock_s=I}}", in: index) == nil)
        #expect(try Self.fieldNames(for: "{os_unfair_lock_s=I}", in: index) == ["_os_unfair_lock_opaque"])
    }

    @Test("A definition of bit fields only gets nothing")
    func namedFieldsReturnsNilForBitFieldOnlyDefinitions() throws {
        let index = Self.index(harvesting: [#"{__flags="isOpen"b1"isVisible"b1}"#])

        #expect(try Self.fieldNames(for: "{__flags=b1b1}", in: index) == nil)
    }

    @Test("Under one set of names the most frequent spelling wins, then the smallest encoding")
    func namedFieldsPrefersTheMostFrequentSpellingThenTheSmallestEncoding() throws {
        let frequent = Self.index(harvesting: [
            #"{Holder="object"@"NSArray"}"#,
            #"{Holder="object"@"NSString"}"#,
            #"{Holder="object"@"NSString"}"#,
        ])
        #expect(try frequent.namedFields(for: Self.decodedType("{Holder=@}"))?.first?.type == .object(name: "NSString"))

        let tied = Self.index(harvesting: [
            #"{Holder="object"@"NSString"}"#,
            #"{Holder="object"@"NSArray"}"#,
        ])
        let tiedReversed = Self.index(harvesting: [
            #"{Holder="object"@"NSArray"}"#,
            #"{Holder="object"@"NSString"}"#,
        ])
        #expect(try tied.namedFields(for: Self.decodedType("{Holder=@}"))?.first?.type == .object(name: "NSArray"))
        #expect(try tiedReversed.namedFields(for: Self.decodedType("{Holder=@}"))?.first?.type == .object(name: "NSArray"))
    }

    // MARK: - Merging

    @Test("Merging two harvests equals one harvest over both")
    func mergedHarvestEqualsOneHarvestOverBothSequences() throws {
        let firstEncodings = [
            #"{CGPoint="x"d"y"d}"#,
            #"{Holder="object"@"NSString"}"#,
            #"{unfair_lock="m_lock"I}"#,
        ]
        let secondEncodings = [
            #"{CGPoint="x"d"y"d}"#,
            #"{Holder="object"@"NSArray"}"#,
            #"{unfair_lock="_lock"I}"#,
            #"{CGSize="width"d"height"d}"#,
        ]

        var merged = Self.index(harvesting: firstEncodings)
        merged.merge(Self.index(harvesting: secondEncodings))
        var mergedInOtherOrder = Self.index(harvesting: secondEncodings)
        mergedInOtherOrder.merge(Self.index(harvesting: firstEncodings))

        let together = Self.index(harvesting: firstEncodings + secondEncodings)
        #expect(merged == together)
        #expect(mergedInOtherOrder == together)
        #expect(together.occurrenceCountsByRecord.values.flatMap(\.values).flatMap(\.values).contains(2))

        var mergedIntoEmpty = ObjCFieldNameIndex()
        mergedIntoEmpty.merge(together)
        #expect(mergedIntoEmpty == together)
    }

    // MARK: - Real Images

    @Test(
        "Harvesting two images of the host cache apart and merging equals harvesting both",
        .enabled(if: FullDyldCache.host != nil, "needs the running system's dyld cache")
    )
    func mergedHarvestOfHostImagesEqualsOneHarvest() throws {
        let cache = try #require(FullDyldCache.host)
        let images = cache.machOFiles().filter { ["Foundation", "AppKit"].contains($0.imagePath.components(separatedBy: "/").last) }
        try #require(images.count == 2)

        var merged = ObjCFieldNameIndex(harvestingInstanceVariablesOf: [images[0]])
        merged.merge(ObjCFieldNameIndex(harvestingInstanceVariablesOf: [images[1]]))

        let together = ObjCFieldNameIndex(harvestingInstanceVariablesOf: images)
        #expect(!together.isEmpty)
        #expect(merged == together)
    }

    @Test(
        "An image read in this process harvests what its file in the host cache does",
        .enabled(if: FullDyldCache.host != nil, "needs the running system's dyld cache")
    )
    func loadedImageHarvestEqualsFileHarvest() throws {
        let cache = try #require(FullDyldCache.host)
        let file = try #require(cache.machOFiles().first { $0.imagePath.hasSuffix("/Foundation.framework/Versions/C/Foundation") })
        let image = try #require(MachOImage(name: "Foundation"))

        let fromFile = ObjCFieldNameIndex(harvestingInstanceVariablesOf: [file])
        let fromImage = ObjCFieldNameIndex(harvestingInstanceVariablesOf: [image])
        #expect(!fromImage.isEmpty)
        #expect(fromImage == fromFile)
    }

    @Test(
        "The host cache names CGPoint and leaves unfair_lock ambiguous",
        .enabled(if: FullDyldCache.host != nil, "needs the running system's dyld cache")
    )
    func hostCacheHarvestNamesCGPointAndLeavesUnfairLockAmbiguous() throws {
        let cache = try #require(FullDyldCache.host)

        let clock = ContinuousClock()
        let start = clock.now
        let index = ObjCFieldNameIndex(harvestingInstanceVariablesOf: cache.machOFiles())
        let duration = clock.now - start
        print("ObjCFieldNameIndex: serial harvest of the host dyld cache took \(duration), \(index.occurrenceCountsByRecord.count) named definitions")

        #expect(try Self.fieldNames(for: "{CGPoint=dd}", in: index) == ["x", "y"])
        let rectangleFields = try #require(try index.namedFields(for: Self.decodedType("{CGRect={CGPoint=dd}{CGSize=dd}}")))
        #expect(rectangleFields.map(\.name) == ["origin", "size"])
        #expect(rectangleFields.first?.type == .struct(name: "CGPoint", fields: [
            ObjCField(type: .double, name: "x"),
            ObjCField(type: .double, name: "y"),
        ]), "the nested names come along")

        let ambiguousLocks = index.occurrenceCountsByRecord.filter { $0.key.tag == "unfair_lock" && $0.value.count > 1 }
        let ambiguousLock = try #require(ambiguousLocks.first, "some layout of unfair_lock is named two ways")
        let unnamedLock = ObjCType.struct(name: "unfair_lock", fields: ambiguousLock.key.layout)
        #expect(index.namedFields(for: unnamedLock) == nil)
    }
}
