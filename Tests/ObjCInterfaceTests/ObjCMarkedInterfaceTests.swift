import Testing
import Foundation
import MachOKit
import ObjCDeclarationRendering
import ObjCIndexing
import Semantic
@testable import ObjCInterface
import ObjCDump

/// A marked rendering, projected to any combination of the switches, reads
/// exactly as the plain rendering with those switches — checked for every
/// class, protocol and category of Foundation. RuntimeViewer's Find searches
/// one marked rendering per declaration under whatever switches the user
/// displays with, so this is the contract it stands on.
///
/// Each class is rendered many times over, and in image mode the Swift
/// runtime laying a class out between two of the renderings would tell them
/// apart: the classes `ObjCInterfaceTests.classNamesReadingAlike(in:machO:)`
/// leaves out are read from the dyld cache file instead
/// (`ObjCInterfaceTests.FileFixture`). Protocols and categories, which no
/// runtime rewrites, are read from the image mapped into this process.
@Suite("Marked ObjC interfaces")
struct ObjCMarkedInterfaceTests {
    private typealias VisibilityOption = ObjCGenerationOptions.VisibilityOption

    private static func options(enabling enabled: Set<VisibilityOption>) -> ObjCGenerationOptions {
        ObjCGenerationOptions(
            stripProtocolConformance: enabled.contains(.stripProtocolConformance),
            stripOverrides: enabled.contains(.stripOverrides),
            stripSynthesizedIvars: enabled.contains(.stripSynthesizedIvars),
            stripSynthesizedMethods: enabled.contains(.stripSynthesizedMethods),
            stripCtorMethod: enabled.contains(.stripCtorMethod),
            stripDtorMethod: enabled.contains(.stripDtorMethod),
            addIvarOffsetComments: enabled.contains(.addIvarOffsetComments),
            addPropertyAttributesComments: enabled.contains(.addPropertyAttributesComments),
            addMethodIMPAddressComments: enabled.contains(.addMethodIMPAddressComments),
            addPropertyAccessorAddressComments: enabled.contains(.addPropertyAccessorAddressComments),
            printExportedDeclarationsOnly: enabled.contains(.printExportedDeclarationsOnly)
        )
    }

    /// Every switch, set: one this helper forgot would never be turned on, and
    /// the combinations below would pass without ever trying it.
    @Test("the option helper turns every switch on")
    func optionHelperCoversEverySwitch() {
        let allOn = Self.options(enabling: Set(VisibilityOption.allCases))
        #expect(VisibilityOption.allCases.allSatisfy(allOn.isEnabled))
    }

    /// Everything off, everything on, each switch alone, each switch left
    /// out, and the strip and comment halves on their own.
    private static let optionCombinations: [ObjCGenerationOptions] = {
        let allOptions = Set(VisibilityOption.allCases)
        var combinations = [options(enabling: []), options(enabling: allOptions)]
        for option in VisibilityOption.allCases {
            combinations.append(options(enabling: [option]))
            combinations.append(options(enabling: allOptions.subtracting([option])))
        }
        combinations.append(options(enabling: allOptions.filter { $0.rawValue.hasPrefix("objc.strip") }))
        combinations.append(options(enabling: allOptions.filter { $0.rawValue.hasPrefix("objc.add") }))
        return combinations
    }()

    /// The plain rendering a marked one reads as before any projection:
    /// nothing stripped, every comment added.
    private static let everythingShown = options(enabling: Set(VisibilityOption.allCases.filter { $0.rawValue.hasPrefix("objc.add") }))

    private static func makeBuilder() async throws -> (builder: ObjCInterfaceBuilder<MachOImage>, indexer: ObjCInterfaceIndexer<MachOImage>) {
        let (indexer, machO) = try await ObjCInterfaceTests.SharedFixture.shared.load()
        return (ObjCInterfaceBuilder(indexer: indexer, machO: machO), indexer)
    }

    /// Foundation read from the dyld cache file, for the classes whose
    /// renderings in the image can change between two readings.
    private static func makeFileBuilder() async throws -> (builder: ObjCInterfaceBuilder<MachOFile>, indexer: ObjCInterfaceIndexer<MachOFile>) {
        let (indexer, machO) = try await ObjCInterfaceTests.FileFixture.shared.load()
        return (ObjCInterfaceBuilder(indexer: indexer, machO: machO), indexer)
    }

    /// Compares every declaration's projections with its plain renderings
    /// and returns the first few that differ, described.
    private static func mismatches(
        of names: [String],
        marked: (String) -> SemanticString?,
        plain: (String, ObjCGenerationOptions) -> SemanticString?
    ) -> [String] {
        var mismatches: [String] = []
        for name in names {
            guard let markedRendering = marked(name) else {
                mismatches.append("\(name): no marked rendering")
                continue
            }
            let separated = markedRendering.frozen().separatingVisibilityRegions()
            if let everything = plain(name, everythingShown)?.frozen(), separated.text != everything {
                mismatches.append("\(name): the marked rendering does not read as everything shown")
            }
            for options in optionCombinations {
                let projected = separated.regions.projection(of: separated.text, where: options.isVisibilityOptionEnabled).text
                guard let rendered = plain(name, options)?.frozen() else { continue }
                if projected != rendered {
                    mismatches.append("\(name) under \(VisibilityOption.allCases.filter(options.isEnabled).map(\.rawValue)):\n\(projected.string)\n--- expected ---\n\(rendered.string)")
                    break
                }
            }
            if mismatches.count >= 5 { break }
        }
        return mismatches
    }

    @Test("every class projects to its plain rendering under every switch combination")
    func classes() async throws {
        let (indexer, machO) = try await ObjCInterfaceTests.SharedFixture.shared.load()
        let builder = ObjCInterfaceBuilder(indexer: indexer, machO: machO)
        let classNamesReadingAlike = ObjCInterfaceTests.classNamesReadingAlike(in: indexer, machO: machO)
        let imageMismatches = Self.mismatches(of: indexer.classNames.filter(classNamesReadingAlike.contains)) {
            builder.markedClassInterface(named: $0)
        } plain: {
            builder.classInterface(named: $0, options: $1)
        }

        let (fileBuilder, fileIndexer) = try await Self.makeFileBuilder()
        let fileClassNames = fileIndexer.classNames.filter { !classNamesReadingAlike.contains($0) }
        #expect(!fileClassNames.isEmpty)
        let fileMismatches = Self.mismatches(of: fileClassNames) {
            fileBuilder.markedClassInterface(named: $0)
        } plain: {
            fileBuilder.classInterface(named: $0, options: $1)
        }

        let mismatches = imageMismatches + fileMismatches
        #expect(mismatches.isEmpty, "\(mismatches.joined(separator: "\n\n"))")
    }

    @Test("every protocol projects to its plain rendering under every switch combination")
    func protocols() async throws {
        let (builder, indexer) = try await Self.makeBuilder()
        let mismatches = Self.mismatches(of: indexer.protocolNames) {
            builder.markedProtocolInterface(named: $0)
        } plain: {
            builder.protocolInterface(named: $0, options: $1)
        }
        #expect(mismatches.isEmpty, "\(mismatches.joined(separator: "\n\n"))")
    }

    @Test("every category projects to its plain rendering under every switch combination")
    func categories() async throws {
        let (builder, indexer) = try await Self.makeBuilder()
        let mismatches = Self.mismatches(of: indexer.categoryNames) {
            builder.markedCategoryInterface(uniqueName: $0)
        } plain: {
            builder.categoryInterface(uniqueName: $0, options: $1)
        }
        #expect(mismatches.isEmpty, "\(mismatches.joined(separator: "\n\n"))")
    }

    /// The projections above prove something about the export filter only if
    /// it leaves something out of Foundation: some class renders empty with
    /// it, and some exported class loses an ivar.
    @Test("the export filter leaves classes and ivars of Foundation out")
    func exportFilterLeavesSomethingOut() async throws {
        let (builder, indexer) = try await Self.makeBuilder()
        let exportedOnly = ObjCGenerationOptions(printExportedDeclarationsOnly: true)
        var emptiedClassCount = 0
        var trimmedClassCount = 0
        for className in indexer.classNames {
            guard let everything = builder.classInterface(named: className)?.string,
                  let exported = builder.classInterface(named: className, options: exportedOnly)?.string
            else { continue }
            if exported.isEmpty {
                emptiedClassCount += 1
            } else if exported != everything {
                trimmedClassCount += 1
            }
        }
        #expect(emptiedClassCount > 0, "no class of Foundation renders empty")
        #expect(trimmedClassCount > 0, "no exported class of Foundation loses an ivar")
    }

    @Test("a customized ivar offset comment and C type spelling project the same way")
    func transformedRendering() async throws {
        let (indexer, machO) = try await ObjCInterfaceTests.SharedFixture.shared.load()
        let builder = ObjCInterfaceBuilder(indexer: indexer, machO: machO)
        let classNamesReadingAlike = ObjCInterfaceTests.classNamesReadingAlike(in: indexer, machO: machO)
        let replacements: [ObjCPrimitiveTypePattern: String] = [.double: "CGFloat"]
        let offsetComment: @Sendable (Int) -> String = { "at byte \($0)" }
        let classesWithIvars = indexer.classNames.filter { classNamesReadingAlike.contains($0) && indexer.classInfoChain(forName: $0)?.first?.ivars.isEmpty == false }.prefix(200)
        let mismatches = Self.mismatches(of: Array(classesWithIvars)) {
            builder.markedClassInterface(named: $0, cTypeReplacements: replacements, ivarOffsetCommentBuilder: offsetComment)
        } plain: {
            builder.classInterface(named: $0, options: $1, cTypeReplacements: replacements, ivarOffsetCommentBuilder: offsetComment)
        }
        #expect(mismatches.isEmpty, "\(mismatches.joined(separator: "\n\n"))")
    }
}
