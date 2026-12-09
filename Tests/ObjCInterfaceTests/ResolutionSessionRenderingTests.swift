import Testing
import Foundation
import MachOKit
import ObjCDeclarationRendering
import ObjCIndexing
import ObjCMetadataSource
import Semantic
@testable import ObjCInterface

/// A batch of renderings sharing one `ObjCResolutionSession` reads exactly as
/// the same renderings made without one — plain under every switch and
/// marked — for every class, protocol and category of Foundation.
///
/// A rendering through the session uses superclasses as the session first
/// read them, so in image mode the Swift runtime laying one out in between
/// would tell the two apart (`RuntimeLaidOutClassTests`): the classes
/// `ObjCInterfaceTests.classNamesReadingAlike(in:machO:)` leaves out are read
/// from the dyld cache file instead (`ObjCInterfaceTests.FileFixture`).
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
        let classNamesReadingAlike = ObjCInterfaceTests.classNamesReadingAlike(in: indexer, machO: machO)
        let imageMismatchingNames = Self.mismatchingNames(
            builder: ObjCInterfaceBuilder(indexer: indexer, machO: machO),
            classNames: indexer.classNames.filter(classNamesReadingAlike.contains),
            protocolNames: indexer.protocolNames,
            categoryNames: indexer.categoryNames
        )

        let (fileIndexer, file) = try await ObjCInterfaceTests.FileFixture.shared.load()
        let fileClassNames = fileIndexer.classNames.filter { !classNamesReadingAlike.contains($0) }
        let fileMismatchingNames = Self.mismatchingNames(
            builder: ObjCInterfaceBuilder(indexer: fileIndexer, machO: file),
            classNames: fileClassNames,
            protocolNames: [],
            categoryNames: []
        )

        #expect(!classNamesReadingAlike.isEmpty)
        #expect(!fileClassNames.isEmpty)
        let mismatchingNames = imageMismatchingNames + fileMismatchingNames
        #expect(mismatchingNames.isEmpty, "\(mismatchingNames.count) differ: \(mismatchingNames.prefix(10))")
    }

    /// The declarations named whose renderings through one shared session
    /// differ from those made without one.
    private static func mismatchingNames<MachO: ObjCMetadataSource>(
        builder: ObjCInterfaceBuilder<MachO>,
        classNames: [String],
        protocolNames: [String],
        categoryNames: [String]
    ) -> [String] {
        let session = ObjCResolutionSession()
        var mismatchingNames: [String] = []
        for name in classNames.sorted() {
            let matches = builder.classInterface(named: name, session: session)?.string == builder.classInterface(named: name)?.string
                && builder.classInterface(named: name, options: Self.everySwitchOn, session: session)?.string
                == builder.classInterface(named: name, options: Self.everySwitchOn)?.string
                && Self.marked(builder.markedClassInterface(named: name, session: session))
                == Self.marked(builder.markedClassInterface(named: name))
            if !matches { mismatchingNames.append(name) }
        }
        for name in protocolNames.sorted() {
            let matches = builder.protocolInterface(named: name, session: session)?.string == builder.protocolInterface(named: name)?.string
                && builder.protocolInterface(named: name, options: Self.everySwitchOn, session: session)?.string
                == builder.protocolInterface(named: name, options: Self.everySwitchOn)?.string
                && Self.marked(builder.markedProtocolInterface(named: name, session: session))
                == Self.marked(builder.markedProtocolInterface(named: name))
            if !matches { mismatchingNames.append(name) }
        }
        for name in categoryNames.sorted() {
            let matches = builder.categoryInterface(uniqueName: name, session: session)?.string == builder.categoryInterface(uniqueName: name)?.string
                && builder.categoryInterface(uniqueName: name, options: Self.everySwitchOn, session: session)?.string
                == builder.categoryInterface(uniqueName: name, options: Self.everySwitchOn)?.string
                && Self.marked(builder.markedCategoryInterface(uniqueName: name, session: session))
                == Self.marked(builder.markedCategoryInterface(uniqueName: name))
            if !matches { mismatchingNames.append(name) }
        }
        return mismatchingNames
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
