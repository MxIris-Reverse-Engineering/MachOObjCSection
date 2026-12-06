import Foundation
import MachOKit
import ObjCDeclarationRendering
import ObjCDiffing
import ObjCDump
import Semantic
import Testing
@testable import ObjCInterface

/// An ivar whose type is an expanded struct or union is annotated field by
/// field in the merged header: each field carries its own presence bitmap
/// and its own two sides, and the struct line keeps only the ivar's own
/// lifecycle. These suites feed hand-written type encodings through the
/// path a version takes — render, record, compare, assemble — so they need
/// no archived cache.
@Suite("Evolution interface: struct and union ivars, field by field")
struct ObjCEvolutionIvarFieldTests {
    private static func makeContext() throws -> ObjCRenderingContext<MachOImage> {
        ObjCRenderingContext(machO: try #require(MachOImage(name: "Foundation")))
    }

    // MARK: - Splitting one rendering

    private static func split(_ typeEncoding: String, name: String = "_flags") throws -> ObjCEvolutionAggregateLines? {
        let context = try makeContext()
        let ivarInfo = ObjCIvarInfo(name: name, typeEncoding: typeEncoding, offset: 8)
        return ObjCEvolutionAggregateLines.make(rendering: ivarInfo.semanticString(using: context), type: ivarInfo.type, context: context)
    }

    @Test("A bit-field struct splits at each field, between its first and last lines")
    func aBitFieldStructSplitsAtEachField() throws {
        let aggregate = try #require(try Self.split(#"{?="_a"b2"_b"b1}"#))
        #expect(aggregate.openingLine.string == "struct {")
        #expect(aggregate.closingLine.string == "    } _flags;")
        #expect(aggregate.fields.map(\.key) == ["_a", "_b"])
        #expect(aggregate.fields.map { $0.lines.map(\.string) } == [["        int _a : 2;"], ["        int _b : 1;"]])
        #expect(aggregate.fields.allSatisfy { $0.aggregate == nil })
    }

    @Test("A nested struct with named fields splits too, and an unnamed field is keyed by its place among the unnamed ones")
    func aNestedStructWithNamedFieldsSplitsRecursively() throws {
        let aggregate = try #require(try Self.split(#"{?="count"i"inner"{?="_x"i"_y"i}""(?="i"i"f"f)}"#, name: "_table"))
        #expect(aggregate.fields.map(\.key) == ["count", "inner", "#0"])
        let inner = try #require(aggregate.fields[1].aggregate)
        #expect(inner.openingLine.string == "        struct {")
        #expect(inner.closingLine.string == "        } inner;")
        #expect(inner.fields.map(\.key) == ["_x", "_y"])
        #expect(inner.fields.map { $0.lines.map(\.string) } == [["            int _x;"], ["            int _y;"]])
        // The anonymous union is a field of its own, split as well.
        #expect(aggregate.fields[2].aggregate?.fields.map(\.key) == ["i", "f"])
    }

    @Test("A struct whose fields are all unnamed does not split: its fields are named by position")
    func aStructWhoseFieldsAreAllUnnamedDoesNotSplit() throws {
        #expect(try Self.split("{?=ii}") == nil)
    }

    @Test("An ivar that is no expanded struct or union does not split")
    func anIvarThatIsNotAnExpandedAggregateDoesNotSplit() throws {
        #expect(try Self.split(#"@"NSString""#) == nil)
        #expect(try Self.split("i") == nil)
    }

    @Test("A struct behind a pointer or an array splits, its declarator on the last line")
    func aStructBehindAPointerOrAnArraySplits() throws {
        #expect(try Self.split(#"^{?="_a"i}"#, name: "_stack")?.closingLine.string == "    } *_stack;")
        #expect(try Self.split(#"[2{?="_a"i}]"#, name: "_tables")?.closingLine.string == "    } _tables[2];")
    }

    // MARK: - The merged class

    private static let containerKey = ObjCAPIKey(rawValue: "class:Example")

    /// The merged `@interface Example` of versions `1.0`, `2.0`, … holding
    /// the given ivars, as the merged header writes it.
    private static func mergedLines(_ ivarsByVersion: [[(name: String, typeEncoding: String)]]) throws -> [String] {
        let context = try makeContext()
        let versions = ivarsByVersion.indices.map { ObjCAPIVersionDescriptor(label: "\($0 + 1).0") }
        var renderings = ObjCEvolutionContainerRenderings()
        renderings.name = "Example"
        renderings.superclassName = "NSObject"
        var containers: [ObjCContainerSnapshot?] = []
        for (versionIndex, ivars) in ivarsByVersion.enumerated() {
            let ivarInfos = ivars.enumerated().map { position, ivar in
                ObjCIvarInfo(name: ivar.name, typeEncoding: ivar.typeEncoding, offset: 8 + 8 * position)
            }
            for ivarInfo in ivarInfos {
                renderings.recordIvar(ivarInfo, for: ObjCMemberRecord.identityKey(of: ivarInfo), at: versionIndex, context: context)
            }
            containers.append(ObjCContainerSnapshot(key: containerKey, name: "Example", kind: .class, members: ivarInfos.map(ObjCMemberRecord.make)))
        }
        let evolution = try ObjCAPIEvolutionBuilder().evolution(of: containers.map { ObjCAPISnapshot(classes: [$0].compactMap { $0 }) }, versions: versions)
        let lines = ObjCEvolutionContainerAssembler(evolution: evolution, availabilityPlatform: nil).lines(
            forContainer: containerKey,
            kind: .class,
            perVersion: containers,
            keptOccurrencesByVersion: [],
            renderings: renderings
        )
        return ObjCEvolutionMarking.renderBlock(lines, versions: versions).string.components(separatedBy: "\n")
    }

    /// The code of the ivar block — the lines between `@interface …{` and
    /// its `}` — without annotations, and each annotation keyed by the code
    /// line it belongs to, indentation included. An annotation on a line of
    /// its own belongs to the code line above it.
    private static func ivarBlock(of lines: [String]) throws -> (code: [String], annotations: [String: String]) {
        var code: [String] = []
        var annotations: [String: String] = [:]
        for line in lines {
            if let annotationRange = line.range(of: "// [") {
                let codePart = String(line[..<annotationRange.lowerBound])
                let annotation = String(line[annotationRange.lowerBound...])
                if codePart.allSatisfy(\.isWhitespace) {
                    let codeLine = try #require(code.last, "an annotation with no code line above it")
                    annotations[codeLine] = annotation
                } else {
                    let codeLine = String(codePart.reversed().drop { $0 == " " }.reversed())
                    code.append(codeLine)
                    annotations[codeLine] = annotation
                }
            } else {
                code.append(line)
            }
        }
        let openingIndex = try #require(code.firstIndex { $0.hasPrefix("@interface ") })
        let closingIndex = try #require(code.firstIndex(of: "}"))
        let blockLines = Array(code[(openingIndex + 1) ..< closingIndex])
        return (blockLines, annotations.filter { blockLines.contains($0.key) })
    }

    private static let flagsGainingABit = [
        [(name: "_flags", typeEncoding: #"{?="_a"b2"_b"b1"_reserved"b29}"#)],
        [(name: "_flags", typeEncoding: #"{?="_a"b2"_b"b1"_c"b1"_reserved"b28}"#)],
    ]

    @Test("A bit field added to a struct ivar is annotated on its own line")
    func anAddedBitFieldIsAnnotatedOnItsOwnLine() throws {
        let block = try Self.ivarBlock(of: Self.mergedLines(Self.flagsGainingABit))
        #expect(block.code == [
            "    struct {",
            "        int _a : 2;",
            "        int _b : 1;",
            "        int _c : 1;",
            "        int _reserved : 28;",
            "    } _flags;",
        ])
        #expect(block.annotations["        int _c : 1;"] == "// [○●] added in 2.0")
        #expect(block.annotations["        int _a : 2;"] == nil)
        #expect(block.annotations["        int _b : 1;"] == nil)
    }

    @Test("The struct line keeps the ivar's change without its two sides")
    func theStructLineKeepsOnlyABareModified() throws {
        let block = try Self.ivarBlock(of: Self.mergedLines(Self.flagsGainingABit))
        #expect(block.annotations["    struct {"] == "// [●●] modified in 2.0")
        #expect(block.annotations["    } _flags;"] == nil)
    }

    @Test("A field that changed shows its own two sides")
    func aModifiedFieldShowsItsOwnTwoSides() throws {
        let block = try Self.ivarBlock(of: Self.mergedLines(Self.flagsGainingABit))
        #expect(block.annotations["        int _reserved : 28;"] == "// [●●] modified in 2.0: int _reserved : 29; → int _reserved : 28;")
    }

    @Test("A removed field stays where it last appeared")
    func aRemovedFieldStaysWhereItLastAppeared() throws {
        let block = try Self.ivarBlock(of: Self.mergedLines([
            [(name: "_flags", typeEncoding: #"{?="_a"b1"_old"b1"_b"b1}"#)],
            [(name: "_flags", typeEncoding: #"{?="_a"b1"_b"b1"_new"b1}"#)],
        ]))
        #expect(block.code == [
            "    struct {",
            "        int _a : 1;",
            "        int _old : 1;",
            "        int _b : 1;",
            "        int _new : 1;",
            "    } _flags;",
        ])
        #expect(block.annotations["        int _old : 1;"] == "// [●○] removed in 2.0")
        #expect(block.annotations["        int _new : 1;"] == "// [○●] added in 2.0")
    }

    @Test("A nested struct with named fields is tracked field by field")
    func aNestedStructIsTrackedFieldByField() throws {
        let block = try Self.ivarBlock(of: Self.mergedLines([
            [(name: "_table", typeEncoding: #"{?="count"i"inner"{?="_x"i"_y"i}}"#)],
            [(name: "_table", typeEncoding: #"{?="count"i"inner"{?="_x"i"_y"i"_z"i}}"#)],
        ]))
        #expect(block.code == [
            "    struct {",
            "        int count;",
            "        struct {",
            "            int _x;",
            "            int _y;",
            "            int _z;",
            "        } inner;",
            "    } _table;",
        ])
        #expect(block.annotations == [
            "    struct {": "// [●●] modified in 2.0",
            "        struct {": "// [●●] modified in 2.0",
            "            int _z;": "// [○●] added in 2.0",
        ])
    }

    @Test("A struct that changed its name states the old and new shell on its line, and its fields stay tracked one by one")
    func aChangedShellIsStatedOnTheStructLine() throws {
        let block = try Self.ivarBlock(of: Self.mergedLines([
            [(name: "_value", typeEncoding: #"{Old="_a"i}"#)],
            [(name: "_value", typeEncoding: #"{New="_a"i"_b"i}"#)],
        ]))
        #expect(block.code == [
            "    struct New {",
            "        int _a;",
            "        int _b;",
            "    } _value;",
        ])
        #expect(block.annotations == [
            "    struct New {": "// [●●] modified in 2.0: struct Old { … } _value; → struct New { … } _value;",
            "        int _b;": "// [○●] added in 2.0",
        ])
    }

    @Test("A shell that changed while every field stayed is all the struct line says")
    func aChangedShellAloneAnnotatesNoField() throws {
        let block = try Self.ivarBlock(of: Self.mergedLines([
            [(name: "_flags", typeEncoding: #"{__flags="_a"b1"_b"b1}"#)],
            [(name: "_flags", typeEncoding: #"{?="_a"b1"_b"b1}"#)],
        ]))
        #expect(block.annotations == [
            "    struct {": "// [●●] modified in 2.0: struct __flags { … } _flags; → struct { … } _flags;",
        ])
    }

    @Test("A declarator that changed is part of the shell")
    func aChangedDeclaratorIsPartOfTheShell() throws {
        let block = try Self.ivarBlock(of: Self.mergedLines([
            [(name: "_tables", typeEncoding: #"[2{?="_a"i}]"#)],
            [(name: "_tables", typeEncoding: #"[3{?="_a"i"_b"i}]"#)],
        ]))
        #expect(block.annotations == [
            "    struct {": "// [●●] modified in 2.0: struct { … } _tables[2]; → struct { … } _tables[3];",
            "        int _b;": "// [○●] added in 2.0",
        ])
    }

    @Test("A nested struct that changed its name states its shell on its own line")
    func aNestedShellChangeIsStatedOnTheNestedLine() throws {
        let block = try Self.ivarBlock(of: Self.mergedLines([
            [(name: "_table", typeEncoding: #"{?="count"i"inner"{A="_x"i}}"#)],
            [(name: "_table", typeEncoding: #"{?="count"i"inner"{B="_x"i"_y"i}}"#)],
        ]))
        #expect(block.annotations == [
            "    struct {": "// [●●] modified in 2.0",
            "        struct B {": "// [●●] modified in 2.0: struct A { … } inner; → struct B { … } inner;",
            "            int _y;": "// [○●] added in 2.0",
        ])
    }

    @Test("An ivar that is an expanded struct in one version and not in another keeps the whole-ivar annotation")
    func anIvarThatStopsExpandingKeepsTheWholeIvarAnnotation() throws {
        let block = try Self.ivarBlock(of: Self.mergedLines([
            [(name: "_value", typeEncoding: #"{?="_a"i}"#)],
            [(name: "_value", typeEncoding: "q")],
        ]))
        #expect(block.annotations == [
            "    long long _value;": "// [●●] modified in 2.0: struct { int _a; } _value; → long long _value;",
        ])
    }

    @Test("An ivar whose fields are all unnamed keeps the whole-ivar annotation")
    func allUnnamedFieldsKeepTheWholeIvarAnnotation() throws {
        let block = try Self.ivarBlock(of: Self.mergedLines([
            [(name: "_pair", typeEncoding: "{?=ii}")],
            [(name: "_pair", typeEncoding: "{?=iii}")],
        ]))
        #expect(block.annotations == [
            "    struct {": "// [●●] modified in 2.0: struct { int x0; int x1; } _pair; → struct { int x0; int x1; int x2; } _pair;",
        ])
    }

    @Test("The fields of an ivar that arrives do not repeat its arrival")
    func fieldsOfAnAddedIvarRepeatNoAnnotation() throws {
        let block = try Self.ivarBlock(of: Self.mergedLines([
            [],
            [(name: "_flags", typeEncoding: #"{?="_a"b1}"#)],
            [(name: "_flags", typeEncoding: #"{?="_a"b1"_b"b1}"#)],
        ]))
        #expect(block.annotations == [
            "    struct {": "// [○●●] added in 2.0 · modified in 3.0",
            "        int _b : 1;": "// [○○●] added in 3.0",
        ])
    }

    @Test("A field compares with the ivar's last appearance across versions the ivar was absent from")
    func aFieldComparesAcrossVersionsTheIvarWasAbsent() throws {
        let block = try Self.ivarBlock(of: Self.mergedLines([
            [(name: "_flags", typeEncoding: #"{?="_a"b1}"#)],
            [],
            [(name: "_flags", typeEncoding: #"{?="_a"b1"_b"b1}"#)],
        ]))
        #expect(block.annotations == [
            "    struct {": "// [●○●] removed in 2.0 · added in 3.0",
            "        int _b : 1;": "// [○○●] added in 3.0",
        ])
    }

    @Test("A field annotation past the column cap moves to the next line, one level deeper than the field")
    func aFieldAnnotationPastTheCapMovesOneLevelDeeper() throws {
        let longName = "_" + String(repeating: "veryLongFlagName", count: 4)
        let lines = try Self.mergedLines([
            [(name: "_flags", typeEncoding: #"{?="_a"b1}"#)],
            [(name: "_flags", typeEncoding: #"{?="_a"b1"\#(longName)"b1}"#)],
        ])
        let fieldLineIndex = try #require(lines.firstIndex(of: "        int \(longName) : 1;"))
        #expect(lines[fieldLineIndex + 1] == "            // [○●] added in 2.0")
    }
}
