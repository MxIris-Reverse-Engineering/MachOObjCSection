import Testing
import Foundation
import MachOKit
import ObjCDeclarationRendering
import ObjCDump
import ObjCIndexing
import ObjCInterface
import ObjCMetadataSource
import Semantic
internal import MachOKitExtensions

/// A builder made with `marksMembers`, over the classes, categories and
/// protocols of AppKit read from the running system's dyld shared cache:
/// separating the marks gives back exactly what the builder renders without
/// them, and the regions and the indexer's member list name each other.
@Suite("ObjC member regions", .enabled(if: FullDyldCache.cachedHost != nil, "needs the running system's dyld cache"))
struct ObjCMemberRegionTests {
    /// What the marked rendering of one declaration must hold against its
    /// plain one and the declaration's members; `nil` when it does.
    private static func violation(
        name: String,
        marked: SemanticString?,
        plain: SemanticString?,
        members: [ObjCInterfaceMember]?,
        instanceVariableNames: [String] = [],
        rendersEveryMember: Bool = true
    ) -> String? {
        guard let marked, let plain, let members else { return "\(name): no rendering or no members" }
        let (separated, annotations) = marked.frozen().separatingAnnotationRegions()
        guard separated == plain.frozen() else { return "\(name): the separated rendering differs" }

        let text = Array(separated.string.utf8)
        let memberByIdentifier = Dictionary(members.map { ($0.identifier, $0) }) { first, _ in first }
        guard memberByIdentifier.count == members.count else { return "\(name): two members of one key" }
        var seenIdentifiers: Set<String> = []
        for region in annotations.regions {
            guard let identifier = region.kind.objcMemberIdentifier else { return "\(name): a region of kind \(region.kind.rawValue)" }
            guard seenIdentifiers.insert(identifier).inserted else { return "\(name): two regions of \(identifier)" }
            guard let member = memberByIdentifier[identifier] else {
                guard identifier.hasPrefix("@ivar ") else { return "\(name): \(identifier) is no member" }
                continue
            }
            let regionText = String(decoding: text[Int(region.utf8Offset) ..< Int(region.utf8Offset + region.utf8Length)], as: UTF8.self)
            for implementation in member.implementations {
                let address = "IMP: 0x" + String(implementation.address, radix: 16, uppercase: true)
                guard regionText.contains(address) else { return "\(name): \(identifier) does not print \(address): \(regionText)" }
            }
        }
        if rendersEveryMember, let missing = members.first(where: { !seenIdentifiers.contains($0.identifier) }) {
            return "\(name): \(missing.identifier) has no region"
        }
        if let missing = instanceVariableNames.first(where: { !seenIdentifiers.contains("@ivar [\(name) \($0)]") }) {
            return "\(name): the instance variable \(missing) has no region"
        }
        return nil
    }

    private static func builders() async throws -> (indexer: ObjCInterfaceIndexer<MachOFile>, marking: ObjCInterfaceBuilder<MachOFile>, plain: ObjCInterfaceBuilder<MachOFile>) {
        let (indexer, machO) = try await ObjCInterfaceMemberAddressTests.appKit.value
        return (indexer, ObjCInterfaceBuilder(indexer: indexer, machO: machO, marksMembers: true), ObjCInterfaceBuilder(indexer: indexer, machO: machO))
    }

    private static func expect(_ violations: [String?], sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(!violations.isEmpty, sourceLocation: sourceLocation)
        let found = violations.compactMap(\.self)
        #expect(found.isEmpty, "\(found.count) violations:\n\(found.prefix(10).joined(separator: "\n"))", sourceLocation: sourceLocation)
    }

    private static let everyAddress = ObjCGenerationOptions(addMethodIMPAddressComments: true, addPropertyAccessorAddressComments: true)

    @Test("the classes of AppKit")
    func classes() async throws {
        let (indexer, marking, plain) = try await Self.builders()
        let classNames = ObjCInterfaceMemberAddressTests.classNames(of: indexer)
        let instanceVariableNamesByClassName = Dictionary(uniqueKeysWithValues: classNames.map { name in
            (name, indexer.classInfoChain(forName: name)?.first?.ivars.map(\.name) ?? [])
        })
        #expect(instanceVariableNamesByClassName.values.joined().count > 100)
        Self.expect(classNames.map { name in
            Self.violation(
                name: name,
                marked: marking.classInterface(named: name, options: Self.everyAddress),
                plain: plain.classInterface(named: name, options: Self.everyAddress),
                members: indexer.members(ofClassNamed: name),
                instanceVariableNames: instanceVariableNamesByClassName[name] ?? []
            )
        })
    }

    @Test("every category of AppKit")
    func categories() async throws {
        let (indexer, marking, plain) = try await Self.builders()
        Self.expect(indexer.categoryNames.map { name in
            Self.violation(
                name: name,
                marked: marking.categoryInterface(uniqueName: name, options: Self.everyAddress),
                plain: plain.categoryInterface(uniqueName: name, options: Self.everyAddress),
                members: indexer.members(ofCategoryNamed: name)
            )
        })
    }

    @Test("every protocol of AppKit")
    func protocols() async throws {
        let (indexer, marking, plain) = try await Self.builders()
        Self.expect(indexer.protocolNames.map { name in
            Self.violation(
                name: name,
                marked: marking.protocolInterface(named: name),
                plain: plain.protocolInterface(named: name),
                members: indexer.members(ofProtocolNamed: name)
            )
        })
    }

    @Test("with the synthesized accessors stripped, a property's region still leads to its getter and setter")
    func strippedAccessors() async throws {
        let (indexer, marking, plain) = try await Self.builders()
        var options = Self.everyAddress
        options.stripSynthesizedMethods = true
        let members = try #require(indexer.members(ofClassNamed: "NSView"))
        let marked = try #require(marking.classInterface(named: "NSView", options: options))
        let violation = Self.violation(name: "NSView", marked: marked, plain: plain.classInterface(named: "NSView", options: options), members: members, rendersEveryMember: false)
        #expect(violation == nil, "\(violation ?? "")")

        let identifiers = Set(marked.frozen().separatingAnnotationRegions().annotations.regions.compactMap(\.kind.objcMemberIdentifier))
        #expect(!identifiers.contains("-[NSView frame]"))
        #expect(identifiers.contains("@property -[NSView frame]"))
        let frame = try #require(members.first { $0.identifier == "@property -[NSView frame]" })
        #expect(frame.implementations.map(\.role) == [.getter, .setter])
    }

    @Test("a marked rendering's projections separate to the plain renderings")
    func markedProjections() async throws {
        let (_, marking, plain) = try await Self.builders()
        let marked = try #require(marking.markedClassInterface(named: "NSView")).frozen().separatingVisibilityRegions()
        var stripping = Self.everyAddress
        stripping.stripSynthesizedMethods = true
        stripping.stripOverrides = true
        for options in [ObjCGenerationOptions.default, Self.everyAddress, stripping] {
            let projected = marked.regions.projection(of: marked.text, where: options.isVisibilityOptionEnabled).text
            #expect(projected.separatingAnnotationRegions().text == plain.classInterface(named: "NSView", options: options)?.frozen())
        }
    }

    @Test("the prefix hosts and MachOSwiftSection see is fixed")
    func kindSpelling() {
        let kind = AnnotationRegion.Kind.objcMember("-[NSView frame]")
        #expect(kind.rawValue == "objcMember.-[NSView frame]")
        #expect(kind.objcMemberIdentifier == "-[NSView frame]")
        #expect(AnnotationRegion.Kind.note.objcMemberIdentifier == nil)
    }
}
