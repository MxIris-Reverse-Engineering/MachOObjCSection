import Testing
import Foundation
import MachO
import MachOFixtureSupport
import MachOKit
internal import MachOKitExtensions
import ObjCDeclarationRendering
import ObjectiveC
@testable import ObjCIndexing

// MARK: - Fixtures

@objc(ObjCInterfaceMemberFixtureBase)
class ObjCInterfaceMemberFixtureBase: NSObject {
    @objc func inheritedMethod() {}
    @objc var inheritedProperty: Int { 0 }
}

@objc(ObjCInterfaceMemberFixtureClass)
final class ObjCInterfaceMemberFixtureClass: ObjCInterfaceMemberFixtureBase {
    /// An instance method and a class method of one selector.
    @objc func sharedSelector() -> Int { 1 }
    @objc(sharedSelector) static func sharedSelectorOfTheClass() -> Int { 2 }

    /// Read through a getter of its own name, which the compiler does not
    /// write into a Swift class's metadata.
    @objc(fixtureEnabled) var isFixtureEnabled: Bool {
        @objc(isFixtureEnabled) get { storage }
        @objc(assignFixtureEnabled:) set { storage = newValue }
    }

    @objc var readOnlyProperty: Int { 3 }

    @objc static var classProperty: Int {
        get { 4 }
        set { _ = newValue }
    }

    private var storage = false
}

@objc(ObjCInterfaceMemberFixtureProtocol)
protocol ObjCInterfaceMemberFixtureProtocol {
    func requiredRequirement()
    var requiredProperty: Int { get }
    @objc optional func optionalRequirement()
}

/// Extending another image's class makes the compiler emit a category.
extension NSUUID: ObjCInterfaceMemberFixtureProtocol {
    func requiredRequirement() {}
    var requiredProperty: Int { 5 }
}

/// Not renamed, so Swift mangles its runtime name.
@objc
protocol ObjCInterfaceMemberMangledNameFixtureProtocol {
    func requirementOfMangledNameProtocol()
}

final class ObjCInterfaceMemberMangledNameFixture: NSObject, ObjCInterfaceMemberMangledNameFixtureProtocol {
    func requirementOfMangledNameProtocol() {}
}

// MARK: - Tests

/// The members the indexer gives a class, a protocol and a category, and the
/// addresses of the code behind them, held to what the Objective-C runtime
/// answers for this bundle's own fixtures.
@Suite("ObjC interface members")
struct ObjCInterfaceMemberTests {
    private static func makeIndexer() async throws -> ObjCInterfaceIndexer<MachOImage> {
        let (machO, imagePath) = try ObjCIndexingTests.fixtureImage()
        let indexer = ObjCInterfaceIndexer(machO: machO, imagePath: imagePath)
        try await indexer.prepare()
        return indexer
    }

    /// The address the function the runtime calls for `selector` has before
    /// this bundle is slid.
    private static func unslidAddress(ofImplementationOf selector: String, in targetClass: AnyClass) throws -> UInt64 {
        let method = try #require(class_getInstanceMethod(targetClass, NSSelectorFromString(selector)), "\(targetClass) has no \(selector)")
        let implementation = method_getImplementation(method)
        var information = Dl_info()
        try #require(dladdr(UnsafeRawPointer(bitPattern: UInt(bitPattern: implementation)), &information) != 0)
        let imageIndex = try #require((0 ..< _dyld_image_count()).first { _dyld_get_image_header($0).map(UnsafeRawPointer.init) == UnsafeRawPointer(information.dli_fbase) })
        return UInt64(Int(bitPattern: UnsafeRawPointer(bitPattern: UInt(bitPattern: implementation))) - _dyld_get_image_vmaddr_slide(imageIndex))
    }

    private static func member(_ name: String, kind: ObjCInterfaceMember.Kind, isClassMember: Bool = false, in members: [ObjCInterfaceMember]?) throws -> ObjCInterfaceMember {
        let matches = try #require(members).filter { $0.name == name && $0.kind == kind && $0.isClassMember == isClassMember }
        try #require(matches.count == 1, "\(matches.count) members named \(name): \(members?.map(\.identifier) ?? [])")
        return matches[0]
    }

    private static let fixtureClassName = "ObjCInterfaceMemberFixtureClass"

    @Test("an instance method and a class method of one selector each have their own address")
    func methodsOfOneSelectorAreToldApart() async throws {
        let members = try await Self.makeIndexer().members(ofClassNamed: Self.fixtureClassName)
        let instanceMethod = try Self.member("sharedSelector", kind: .method, in: members)
        let classMethod = try Self.member("sharedSelector", kind: .method, isClassMember: true, in: members)

        #expect(instanceMethod.identifier == "-[ObjCInterfaceMemberFixtureClass sharedSelector]")
        #expect(classMethod.identifier == "+[ObjCInterfaceMemberFixtureClass sharedSelector]")
        let instanceMethodAddress = try Self.unslidAddress(ofImplementationOf: "sharedSelector", in: ObjCInterfaceMemberFixtureClass.self)
        #expect(instanceMethod.implementations == [.init(
            role: .method,
            selector: "sharedSelector",
            symbolName: "-[ObjCInterfaceMemberFixtureClass sharedSelector]",
            address: instanceMethodAddress
        )])
        let metaclass: AnyClass = try #require(object_getClass(ObjCInterfaceMemberFixtureClass.self))
        let classMethodAddress = try Self.unslidAddress(ofImplementationOf: "sharedSelector", in: metaclass)
        #expect(classMethod.implementations.map(\.address) == [classMethodAddress])
        #expect(classMethodAddress != instanceMethodAddress)
    }

    @Test("a property has one implementation per accessor, found by the accessors' own names")
    func propertyAccessorsAreFound() async throws {
        let members = try await Self.makeIndexer().members(ofClassNamed: Self.fixtureClassName)

        let readOnly = try Self.member("readOnlyProperty", kind: .property, in: members)
        #expect(readOnly.implementations.map(\.role) == [.getter])

        let classProperty = try Self.member("classProperty", kind: .property, isClassMember: true, in: members)
        #expect(classProperty.implementations.map(\.symbolName) == ["+[ObjCInterfaceMemberFixtureClass classProperty]", "+[ObjCInterfaceMemberFixtureClass setClassProperty:]"])
    }

    @Test("a property whose attributes name its getter and setter has the code of those")
    func customAccessors() async throws {
        let libraryURL = try FixtureCompiler.shared.dynamicLibrary(
            named: "ObjCInterfaceMemberCustomAccessors",
            language: .c,
            sourceFiles: [FixtureSourceFile(name: "CustomAccessors.m", contents: """
            #import <Foundation/Foundation.h>
            @interface CustomAccessorsFixture : NSObject
            @property (getter=isEnabled, setter=assignEnabled:) BOOL enabled;
            @end
            @implementation CustomAccessorsFixture
            @end
            """)],
            arguments: ["-framework", "Foundation"]
        )
        let machO = try HostSlice.machOFile(at: libraryURL)
        let indexer = ObjCInterfaceIndexer(machO: machO, imagePath: libraryURL.path)
        try await indexer.prepare()

        let property = try Self.member("enabled", kind: .property, in: indexer.members(ofClassNamed: "CustomAccessorsFixture"))
        #expect(property.implementations.map(\.role) == [.getter, .setter])
        #expect(property.implementations.map(\.selector) == ["isEnabled", "assignEnabled:"])
        let symbolAddresses = ["-[CustomAccessorsFixture isEnabled]", "-[CustomAccessorsFixture assignEnabled:]"].map { symbolName in
            machO.symbols.first { $0.name == symbolName }.map { UInt64($0.offset) }
        }
        #expect(property.implementations.map(\.address) == symbolAddresses)
    }

    @Test("a renamed property of a Swift class, whose metadata does not name its accessors, has no code of its own")
    func renamedSwiftProperty() async throws {
        let members = try await Self.makeIndexer().members(ofClassNamed: Self.fixtureClassName)
        let renamed = try Self.member("fixtureEnabled", kind: .property, in: members)
        #expect(renamed.identifier == "@property -[ObjCInterfaceMemberFixtureClass fixtureEnabled]")
        #expect(renamed.implementations.isEmpty)
        for accessorSelector in ["isFixtureEnabled", "assignFixtureEnabled:"] {
            let address = try Self.unslidAddress(ofImplementationOf: accessorSelector, in: ObjCInterfaceMemberFixtureClass.self)
            #expect(try Self.member(accessorSelector, kind: .method, in: members).implementations.map(\.address) == [address])
        }
    }

    @Test("a class's members are its own, not its superclass's")
    func inheritedMembersAreLeftOut() async throws {
        let indexer = try await Self.makeIndexer()
        let names = try #require(indexer.members(ofClassNamed: Self.fixtureClassName)).map(\.name)
        #expect(!names.contains("inheritedMethod"))
        #expect(!names.contains("inheritedProperty"))
        let baseNames = try #require(indexer.members(ofClassNamed: "ObjCInterfaceMemberFixtureBase")).map(\.name)
        #expect(baseNames.contains("inheritedMethod") && baseNames.contains("inheritedProperty"))
    }

    @Test("a protocol's requirements are listed with no implementation, the optional ones too")
    func requirementsHaveNoImplementation() async throws {
        let members = try #require(try await Self.makeIndexer().members(ofProtocolNamed: "ObjCInterfaceMemberFixtureProtocol"))
        #expect(Set(members.filter { $0.kind == .method }.map(\.name)).isSuperset(of: ["requiredRequirement", "optionalRequirement"]))
        #expect(members.contains { $0.kind == .property && $0.name == "requiredProperty" })
        #expect(members.allSatisfy { $0.implementations.isEmpty })
    }

    @Test("a category's members carry the category's name")
    func categoryMembersCarryTheCategoryName() async throws {
        let indexer = try await Self.makeIndexer()
        let categoryName = try #require(indexer.categoryNames.first { $0.hasPrefix("NSUUID(") })
        let members = indexer.members(ofCategoryNamed: categoryName)
        let method = try Self.member("requiredRequirement", kind: .method, in: members)
        #expect(method.implementations.map(\.symbolName) == ["-[\(categoryName) requiredRequirement]"])
        let methodAddress = try Self.unslidAddress(ofImplementationOf: "requiredRequirement", in: NSUUID.self)
        #expect(method.implementations.map(\.address) == [methodAddress])
        let property = try Self.member("requiredProperty", kind: .property, in: members)
        #expect(property.implementations.map(\.role) == [.getter])
    }

    @Test("a name the image does not have has no members")
    func unknownNamesHaveNoMembers() async throws {
        let indexer = try await Self.makeIndexer()
        #expect(indexer.members(ofClassNamed: "NoSuchClass") == nil)
        #expect(indexer.members(ofProtocolNamed: "NoSuchProtocol") == nil)
        #expect(indexer.members(ofCategoryNamed: "NoSuchClass(NoSuchCategory)") == nil)
    }

    @Test("a selector listed twice gives two identifiers")
    func repeatedSelectorsAreNumbered() {
        var numbering = ObjCMemberIdentifierNumbering()
        let identifiers = [
            numbering.identifier(ofMethod: "run", isClassMethod: false, inDeclarationNamed: "Runner"),
            numbering.identifier(ofMethod: "run", isClassMethod: true, inDeclarationNamed: "Runner"),
            numbering.identifier(ofMethod: "run", isClassMethod: false, inDeclarationNamed: "Runner"),
            numbering.identifier(ofProperty: "run", isClassProperty: false, inDeclarationNamed: "Runner"),
            numbering.identifier(ofMethod: "run", isClassMethod: false, inDeclarationNamed: "Runner"),
        ]
        #expect(identifiers == ["-[Runner run]", "+[Runner run]", "-[Runner run] #2", "@property -[Runner run]", "-[Runner run] #3"])
    }

    // MARK: - Protocols declared in Swift

    @Test("a protocol Swift declares is told from one Objective-C does, renamed or not")
    func swiftDefinedProtocols() async throws {
        let indexer = try await Self.makeIndexer()
        #expect(indexer.isSwiftDefinedProtocol(named: "ObjCInterfaceMemberFixtureProtocol"))
        let mangledName = try #require(indexer.protocolNames.first { $0.hasPrefix("_TtP") && $0.contains("ObjCInterfaceMemberMangledNameFixtureProtocol") })
        #expect(indexer.isSwiftDefinedProtocol(named: mangledName))
        #expect(!indexer.isSwiftDefinedProtocol(named: "NoSuchProtocol"))

        let foundation = try #require(MachOImage(name: "Foundation"))
        let foundationIndexer = ObjCInterfaceIndexer(machO: foundation, imagePath: foundation.imagePath)
        try await foundationIndexer.prepare()
        #expect(foundationIndexer.protocolRecord(forName: "NSCopying") != nil)
        #expect(!foundationIndexer.isSwiftDefinedProtocol(named: "NSCopying"))
    }

    @Test("one bit of the flags decides, whatever the runtime set beside it", arguments: [
        (0x0000_0001, true), (0x6000_0001, true), (0x0000_0000, false), (0x6000_0000, false), (0x0000_0002, false),
    ] as [(UInt32, Bool)])
    func flagsDecide(flags: UInt32, isSwiftDefined: Bool) {
        #expect(ObjCProtocolRecord.isSwiftDefined(name: "RenamedProtocol", flags: flags) == isSwiftDefined)
    }

    @Test("of a protocol's several records one written by Swift is enough, first or last", arguments: [[1, 0], [0, 1], [0, 1, 0]] as [[UInt32]])
    func anyRecordDecides(flagsOfRecords: [UInt32]) {
        var collector = SwiftDefinedProtocolNameCollector()
        for flags in flagsOfRecords {
            collector.collect(name: "SharedProtocol", flags: flags)
            collector.collect(name: "ClangProtocol", flags: 0)
        }
        #expect(collector.names == ["SharedProtocol"])
    }

    @Test("a name Swift mangled decides where clang wrote the record")
    func mangledNameDecides() {
        #expect(ObjCProtocolRecord.isSwiftDefined(name: "_TtP13DVTNFASupport24NFAImageDownloadObserver_", flags: 0))
        #expect(!ObjCProtocolRecord.isSwiftDefined(name: "_TtC13DVTNFASupport24NFAImageDownloadObserver", flags: 0))
    }
}
