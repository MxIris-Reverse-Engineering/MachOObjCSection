import Testing
import Foundation
import MachOKit
import ObjCDeclarationRendering
import ObjCIndexing
import ObjCInterface
import ObjCMetadataSource
import Semantic
internal import MachOKitExtensions

/// The addresses the indexer gives a declaration's members are the ones its
/// interface prints, over the classes and categories of AppKit read from the
/// running system's dyld shared cache.
@Suite("ObjC member addresses against the interface", .enabled(if: FullDyldCache.cachedHost != nil, "needs the running system's dyld cache"))
struct ObjCInterfaceMemberAddressTests {
    private static let everyAddress = ObjCGenerationOptions(addMethodIMPAddressComments: true, addPropertyAccessorAddressComments: true)

    static let appKit = Task<(indexer: ObjCInterfaceIndexer<MachOFile>, machO: MachOFile), any Swift.Error> {
        let machO = try #require(try FullDyldCache.cachedHost?.mainCache.machOFile(by: .name("AppKit")), "no AppKit in the dyld cache")
        let indexer = ObjCInterfaceIndexer(machO: machO, imagePath: machO.imagePath)
        try await indexer.prepare()
        return (indexer, machO)
    }

    /// AppKit's classes with `OBJC_SECTION_EVERY_APPKIT_CLASS` set, which take
    /// minutes to render; otherwise the same sixteenth of them each run, and `NSView`, whose
    /// accessors have names of their own.
    static func classNames(of indexer: ObjCInterfaceIndexer<MachOFile>) -> [String] {
        // The indexer lists them in an order of its own each run.
        let classNames = indexer.classNames.sorted()
        guard ProcessInfo.processInfo.environment["OBJC_SECTION_EVERY_APPKIT_CLASS"] == nil else { return classNames }
        return classNames.enumerated().filter { $0.offset.isMultiple(of: 16) || $0.element == "NSView" }.map(\.element)
    }

    /// The addresses `interface` prints in comments labelled `label`, in order.
    /// A `getter IMP` is no `IMP`.
    private static func addresses(labelled label: String, in interface: SemanticString) -> [String] {
        interface.string.split(separator: "\n").flatMap { line -> [String] in
            let pieces = line.components(separatedBy: " IMP: ")
            return zip(pieces, pieces.dropFirst()).compactMap { textBefore, textAfter -> String? in
                let accessor = ["getter", "setter"].first { textBefore.hasSuffix($0) }
                guard (accessor.map { "\($0) IMP" } ?? "IMP") == label else { return nil }
                return String(textAfter.prefix { $0.isHexDigit || $0 == "x" })
            }
        }
    }

    private static func hexadecimal(_ address: UInt64) -> String { "0x\(String(address, radix: 16, uppercase: true))" }

    private static func expect(_ members: [ObjCInterfaceMember]?, toHaveTheAddressesOf interface: SemanticString?, name: String) throws {
        let members = try #require(members, "\(name) has no members")
        let interface = try #require(interface, "\(name) has no interface")
        func addresses(_ role: ObjCInterfaceMember.Implementation.Role) -> [String] {
            members.flatMap(\.implementations).filter { $0.role == role }.map { hexadecimal($0.address) }.sorted()
        }
        #expect(addresses(.method) == Self.addresses(labelled: "IMP", in: interface).sorted(), "\(name)")
        #expect(addresses(.getter) == Self.addresses(labelled: "getter IMP", in: interface).sorted(), "\(name)")
        #expect(addresses(.setter) == Self.addresses(labelled: "setter IMP", in: interface).sorted(), "\(name)")
        #expect(Set(members.map(\.identifier)).count == members.count, "\(name) repeats an identifier")
    }

    @Test("the classes of AppKit")
    func classes() async throws {
        let (indexer, machO) = try await Self.appKit.value
        let builder = ObjCInterfaceBuilder(indexer: indexer, machO: machO)
        let viewMembers = try #require(indexer.members(ofClassNamed: "NSView"))
        #expect(viewMembers.count > 500)
        for className in Self.classNames(of: indexer) {
            try Self.expect(indexer.members(ofClassNamed: className), toHaveTheAddressesOf: builder.classInterface(named: className, options: Self.everyAddress), name: className)
        }
    }

    @Test("every category of AppKit")
    func categories() async throws {
        let (indexer, machO) = try await Self.appKit.value
        let builder = ObjCInterfaceBuilder(indexer: indexer, machO: machO)
        #expect(!indexer.categoryNames.isEmpty)
        for categoryName in indexer.categoryNames {
            try Self.expect(indexer.members(ofCategoryNamed: categoryName), toHaveTheAddressesOf: builder.categoryInterface(uniqueName: categoryName, options: Self.everyAddress), name: categoryName)
        }
    }

    @Test("no protocol of AppKit has code")
    func protocols() async throws {
        let (indexer, _) = try await Self.appKit.value
        for protocolName in indexer.protocolNames {
            let members = try #require(indexer.members(ofProtocolNamed: protocolName))
            #expect(members.allSatisfy { $0.implementations.isEmpty }, "\(protocolName)")
        }
    }
}
