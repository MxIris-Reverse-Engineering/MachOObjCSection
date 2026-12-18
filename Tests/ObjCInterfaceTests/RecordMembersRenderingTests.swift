import Testing
import Foundation
import MachOKit
import ObjCDeclarationRendering
@testable import ObjCIndexing
import ObjCInterface
import Semantic

/// The fields of a listed C struct or union printed on their own, for a host
/// that puts them inside a declaration of its own — a C++ class whose
/// definition the type encodings also spell. They are the lines the
/// definition prints between its braces, field names borrowed alike.
///
/// Every image is read from the running system's dyld shared cache on disk,
/// through the fixture ``FieldNameIndexRenderingTests`` prepares them with.
@Suite(
    "Struct and union members printed without their definition",
    .enabled(if: FullDyldCache.host != nil, "needs the running system's dyld cache")
)
struct RecordMembersRenderingTests {
    private typealias HostCacheFixture = FieldNameIndexRenderingTests.HostCacheFixture

    // MARK: - Helpers

    /// An index holding exactly the definitions `encodings` name, as if they
    /// were instance variables of some other image.
    private static func suppliedIndex(harvesting encodings: [String]) -> ObjCFieldNameIndex {
        var index = ObjCFieldNameIndex()
        for encoding in encodings {
            index.harvestInstanceVariable(encoding: encoding)
        }
        return index
    }

    /// The atoms of `semanticString` that print something.
    private static func printingAtoms(of semanticString: SemanticString) -> [AtomicComponent] {
        semanticString.components.filter { !$0.string.isEmpty }
    }

    /// Expects `members` to be one field a line, indented one level, beginning
    /// and ending with a line break, and `definition` to be
    /// `<keyword> <name> {`, those very atoms, then `}`.
    private static func expect(
        _ definition: SemanticString,
        keyword: String,
        name: String,
        toEnclose members: SemanticString,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let membersText = members.string
        #expect(membersText.hasPrefix("\n"), "\(keyword) \(name): \(membersText)", sourceLocation: sourceLocation)
        #expect(membersText.hasSuffix("\n"), "\(keyword) \(name): \(membersText)", sourceLocation: sourceLocation)
        #expect(
            membersText.split(separator: "\n").allSatisfy { $0.hasPrefix("    ") },
            "every line of \(keyword) \(name) is indented: \(membersText)",
            sourceLocation: sourceLocation
        )
        #expect(definition.string == "\(keyword) \(name) {" + membersText + "}", sourceLocation: sourceLocation)

        let definitionAtoms = printingAtoms(of: definition)
        let memberAtoms = printingAtoms(of: members)
        #expect(
            Array(definitionAtoms.suffix(memberAtoms.count + 1).dropLast()) == memberAtoms,
            "the members of \(keyword) \(name) keep the definition's semantic types",
            sourceLocation: sourceLocation
        )
        #expect(definitionAtoms.last?.string == "}", sourceLocation: sourceLocation)
    }

    // MARK: - Structs

    @Test("A struct's members are the lines its definition prints between the braces")
    func structMembersAreTheLinesBetweenTheDefinitionsBraces() async throws {
        let (indexer, machO) = try await HostCacheFixture.shared.indexer(forFrameworkNamed: "QuartzCore")
        let builder = ObjCInterfaceBuilder(indexer: indexer, machO: machO)
        let structNames = indexer.structNames
        try #require(!structNames.isEmpty)

        for name in structNames {
            let members = try #require(builder.structMembers(named: name), "struct \(name)")
            let definition = try #require(builder.structInterface(named: name), "struct \(name)")
            Self.expect(definition, keyword: "struct", name: name, toEnclose: members)
        }

        // The options reach the members as they reach the definition.
        let replacements: [ObjCPrimitiveTypePattern: String] = [.double: "CGFloat"]
        let members = try #require(builder.structMembers(named: "CGPoint", cTypeReplacements: replacements))
        #expect(members.string == "\n    CGFloat x;\n    CGFloat y;\n")
        let definition = try #require(builder.structInterface(named: "CGPoint", cTypeReplacements: replacements))
        Self.expect(definition, keyword: "struct", name: "CGPoint", toEnclose: members)

        // The indexer prints the same members as the builder that wraps it.
        let context = ObjCRenderingContext(machO: machO)
        let indexerMembers = try #require(indexer.structMembersSemanticString(forName: "CGPoint", context: context))
        #expect(indexerMembers.string == "\n    double x;\n    double y;\n")
    }

    @Test("A struct's members take borrowed field names as its definition does")
    func structMembersBorrowFieldNamesAsTheDefinitionDoes() async throws {
        let (indexer, machO) = try await HostCacheFixture.shared.indexer(forFrameworkNamed: "Foundation")

        let plain = try #require(ObjCInterfaceBuilder(indexer: indexer, machO: machO).structMembers(named: "CGPoint"))
        #expect(plain.string == "\n    double x0;\n    double x1;\n", "Foundation itself names no field of CGPoint")

        let supplied = Self.suppliedIndex(harvesting: [#"{CGPoint="x"d"y"d}"#])
        let borrowingBuilder = ObjCInterfaceBuilder(indexer: indexer, machO: machO, fieldNameIndex: supplied)
        let borrowed = try #require(borrowingBuilder.structMembers(named: "CGPoint"))
        #expect(borrowed.string == "\n    double x;\n    double y;\n")
        let definition = try #require(borrowingBuilder.structInterface(named: "CGPoint"))
        Self.expect(definition, keyword: "struct", name: "CGPoint", toEnclose: borrowed)

        // Every struct of the image, with the names of the whole cache.
        let wholeCache = try await HostCacheFixture.shared.wholeCacheHarvest()
        let wholeCacheBuilder = ObjCInterfaceBuilder(indexer: indexer, machO: machO, fieldNameIndex: wholeCache)
        for name in indexer.structNames {
            let members = try #require(wholeCacheBuilder.structMembers(named: name), "struct \(name)")
            let definition = try #require(wholeCacheBuilder.structInterface(named: name), "struct \(name)")
            Self.expect(definition, keyword: "struct", name: name, toEnclose: members)
        }
        let rectangle = try #require(wholeCacheBuilder.structMembers(named: "CGRect"))
        #expect(rectangle.string.contains("struct CGPoint origin;"))
        #expect(rectangle.string.contains("struct CGSize size;"))

        // The image's own instance variables name a struct with no index given.
        let (quartzCoreIndexer, quartzCore) = try await HostCacheFixture.shared.indexer(forFrameworkNamed: "QuartzCore")
        let ownNames = try #require(ObjCInterfaceBuilder(indexer: quartzCoreIndexer, machO: quartzCore).structMembers(named: "CAPoint3D"))
        #expect(ownNames.string == "\n    double x;\n    double y;\n    double z;\n")
    }

    // MARK: - Unions

    @Test("A union's members print as a struct's do")
    func unionMembersPrintLikeStructMembers() async throws {
        // SpriteKit passes GLKit's vector union to methods only; GLKit keeps
        // one in an instance variable, anonymous members and all.
        let (indexer, machO) = try await HostCacheFixture.shared.indexer(forFrameworkNamed: "SpriteKit")
        let wholeCache = try await HostCacheFixture.shared.wholeCacheHarvest()
        let unionNames = indexer.unionNames
        try #require(unionNames.contains("_GLKVector3"))

        for fieldNameIndex in [ObjCFieldNameIndex(), wholeCache] {
            let builder = ObjCInterfaceBuilder(indexer: indexer, machO: machO, fieldNameIndex: fieldNameIndex)
            for name in unionNames {
                let members = try #require(builder.unionMembers(named: name), "union \(name)")
                let definition = try #require(builder.unionInterface(named: name), "union \(name)")
                Self.expect(definition, keyword: "union", name: name, toEnclose: members)
            }
        }

        let plain = try #require(ObjCInterfaceBuilder(indexer: indexer, machO: machO).unionMembers(named: "_GLKVector3"))
        #expect(plain.string.contains("float x0;"))
        let borrowed = try #require(ObjCInterfaceBuilder(indexer: indexer, machO: machO, fieldNameIndex: wholeCache).unionMembers(named: "_GLKVector3"))
        for field in ["float x;", "float y;", "float z;", "float v[3];"] {
            #expect(borrowed.string.contains(field), "\(field) in \(borrowed.string)")
        }
        #expect(!borrowed.string.contains("x0;"))

        let context = ObjCRenderingContext(machO: machO)
        let indexerMembers = try #require(indexer.unionMembersSemanticString(forName: "_GLKVector3", context: context, fieldNameIndex: wholeCache))
        #expect(indexerMembers.string.contains("float x;"))
    }

    // MARK: - Unknown Names

    @Test("A name the image lists no struct or union of has no members")
    func membersOfAnUnknownRecordAreNil() async throws {
        let (indexer, machO) = try await HostCacheFixture.shared.indexer(forFrameworkNamed: "QuartzCore")
        let builder = ObjCInterfaceBuilder(indexer: indexer, machO: machO)
        let context = ObjCRenderingContext(machO: machO)

        #expect(builder.structMembers(named: "NoSuchStruct") == nil)
        #expect(builder.unionMembers(named: "NoSuchUnion") == nil)
        #expect(indexer.structMembersSemanticString(forName: "NoSuchStruct", context: context) == nil)
        #expect(indexer.unionMembersSemanticString(forName: "NoSuchUnion", context: context) == nil)

        // A struct is no union, and the other way round.
        #expect(indexer.containsStruct(named: "CGPoint"))
        #expect(!indexer.containsUnion(named: "CGPoint"))
        #expect(builder.unionMembers(named: "CGPoint") == nil)

        // QuartzCore has a ContentStreamClientFrame only inside other structs
        // of its instance variables: it is not listed, so it has no members.
        #expect(!indexer.containsStruct(named: "ContentStreamClientFrame"))
        #expect(builder.structMembers(named: "ContentStreamClientFrame") == nil)
        let wholeCache = try await HostCacheFixture.shared.wholeCacheHarvest()
        #expect(ObjCInterfaceBuilder(indexer: indexer, machO: machO, fieldNameIndex: wholeCache).structMembers(named: "ContentStreamClientFrame") == nil)
    }

    // MARK: - Definitions

    @Test("A definition prints as it did before its members could be printed alone")
    func definitionsPrintAsBefore() async throws {
        let (foundationIndexer, foundation) = try await HostCacheFixture.shared.indexer(forFrameworkNamed: "Foundation")
        let foundationPoint = try #require(ObjCInterfaceBuilder(indexer: foundationIndexer, machO: foundation).structInterface(named: "CGPoint"))
        #expect(foundationPoint.string == "struct CGPoint {\n    double x0;\n    double x1;\n}")

        let (appKitIndexer, appKit) = try await HostCacheFixture.shared.indexer(forFrameworkNamed: "AppKit")
        let appKitBuilder = ObjCInterfaceBuilder(indexer: appKitIndexer, machO: appKit)
        let appKitPoint = try #require(appKitBuilder.structInterface(named: "CGPoint"))
        #expect(appKitPoint.string == "struct CGPoint {\n    double x;\n    double y;\n}")
        let appKitRectangle = try #require(appKitBuilder.structInterface(named: "CGRect"))
        #expect(appKitRectangle.string == "struct CGRect {\n    struct CGPoint origin;\n    struct CGSize size;\n}")
    }
}
