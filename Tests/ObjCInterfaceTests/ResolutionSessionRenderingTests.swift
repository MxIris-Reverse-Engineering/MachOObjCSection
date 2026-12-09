import Testing
import Foundation
import MachOKit
import ObjCDeclarationRendering
import ObjCIndexing
import Semantic
@testable import ObjCInterface

/// A batch of renderings sharing one `ObjCResolutionSession` reads exactly as
/// the same renderings made without one — plain under every switch and
/// marked — for every class, protocol and category of Foundation.
@Suite("Rendering with a resolution session")
struct ResolutionSessionRenderingTests {
    private static let everySwitchOn = ObjCGenerationOptions(
        stripProtocolConformance: true,
        stripOverrides: true,
        stripSynthesizedIvars: true,
        stripSynthesizedMethods: true,
        stripCtorMethod: true,
        stripDtorMethod: true,
        addIvarOffsetComments: true,
        addPropertyAttributesComments: true,
        addMethodIMPAddressComments: true,
        addPropertyAccessorAddressComments: true,
        printExportedDeclarationsOnly: true
    )

    @Test("Every declaration renders the same through a shared session as without one")
    func sessionRenderingsMatch() async throws {
        let (indexer, machO) = try await ObjCInterfaceTests.SharedFixture.shared.load()
        let builder = ObjCInterfaceBuilder(indexer: indexer, machO: machO)
        let session = ObjCResolutionSession()

        var mismatchingNames: [String] = []
        for name in indexer.classNames.sorted() {
            let matches = builder.classInterface(named: name, session: session)?.string == builder.classInterface(named: name)?.string
                && builder.classInterface(named: name, options: Self.everySwitchOn, session: session)?.string
                == builder.classInterface(named: name, options: Self.everySwitchOn)?.string
                && Self.marked(builder.markedClassInterface(named: name, session: session))
                == Self.marked(builder.markedClassInterface(named: name))
            if !matches { mismatchingNames.append(name) }
        }
        for name in indexer.protocolNames.sorted() {
            let matches = builder.protocolInterface(named: name, session: session)?.string == builder.protocolInterface(named: name)?.string
                && builder.protocolInterface(named: name, options: Self.everySwitchOn, session: session)?.string
                == builder.protocolInterface(named: name, options: Self.everySwitchOn)?.string
                && Self.marked(builder.markedProtocolInterface(named: name, session: session))
                == Self.marked(builder.markedProtocolInterface(named: name))
            if !matches { mismatchingNames.append(name) }
        }
        for name in indexer.categoryNames.sorted() {
            let matches = builder.categoryInterface(uniqueName: name, session: session)?.string == builder.categoryInterface(uniqueName: name)?.string
                && builder.categoryInterface(uniqueName: name, options: Self.everySwitchOn, session: session)?.string
                == builder.categoryInterface(uniqueName: name, options: Self.everySwitchOn)?.string
                && Self.marked(builder.markedCategoryInterface(uniqueName: name, session: session))
                == Self.marked(builder.markedCategoryInterface(uniqueName: name))
            if !matches { mismatchingNames.append(name) }
        }
        #expect(!indexer.classNames.isEmpty)
        #expect(mismatchingNames.isEmpty, "\(mismatchingNames.count) differ: \(mismatchingNames.prefix(10))")
    }

    @Test("A name the image does not have renders nothing, with a session too")
    func unknownNamesRenderNothing() async throws {
        let (indexer, machO) = try await ObjCInterfaceTests.SharedFixture.shared.load()
        let builder = ObjCInterfaceBuilder(indexer: indexer, machO: machO)
        let session = ObjCResolutionSession()
        #expect(builder.classInterface(named: "NoSuchClassOfThisImage", session: session) == nil)
        #expect(builder.markedClassInterface(named: "NoSuchClassOfThisImage", session: session) == nil)
        #expect(builder.protocolInterface(named: "NoSuchProtocolOfThisImage", session: session) == nil)
        #expect(builder.categoryInterface(uniqueName: "NoSuchClass(NoSuchCategory)", session: session) == nil)
    }

    /// A marked rendering's text and visibility regions, comparable.
    private static func marked(_ rendering: SemanticString?) -> MarkedRendering? {
        guard let rendering else { return nil }
        let separated = rendering.frozen().separatingVisibilityRegions()
        return MarkedRendering(text: separated.text.string, regions: separated.regions)
    }

    private struct MarkedRendering: Equatable {
        let text: String

        let regions: VisibilityRegionTable
    }
}
