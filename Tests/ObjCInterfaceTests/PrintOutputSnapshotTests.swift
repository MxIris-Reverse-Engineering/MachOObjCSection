import Testing
import Foundation
import MachOKit
import ObjCDeclarationRendering
import ObjCDiffing
import ObjCIndexing
import ObjCMetadataSource
import Semantic
internal import MachOKitExtensions
@testable import ObjCInterface

/// Writes what this library prints of a fixed set of images into a directory,
/// so two builds can be compared byte for byte with `diff -r`.
///
/// Runs only when `MACHOOBJCSECTION_PRINT_OUTPUT_SNAPSHOT_DIRECTORY` names a
/// directory; a subdirectory per image is written there:
///
/// - `names.txt` — the class, protocol, category, struct and union names,
///   sorted.
/// - `events.txt` — every event `prepare()` emits, in arrival order.
/// - `headers-default.txt` — each class's, protocol's and category's plain
///   header under the default options.
/// - `headers-every-switch.txt` — the same with every switch on.
/// - `headers-marked.txt` — each marked header: its text, its visibility
///   regions and their conditions.
/// - `structs-and-unions.txt` — each C struct and union definition.
/// - `api-snapshot.json` — the persisted API snapshot.
///
/// The images are Foundation, AppKit and CoreData mapped into this process,
/// and Foundation read from the dyld shared cache on disk. Uses only the API
/// the library had before the indexer stopped keeping members (proposal
/// "index memory slimming"), so the same file writes the "before" output.
/// The declared type names are written by `ObjCTypeIndexingTests`.
@Suite(
    "Print output snapshot",
    .serialized,
    .enabled(if: PrintOutputSnapshotDirectory.url != nil)
)
struct PrintOutputSnapshotTests {
    static let frameworkNames = ["Foundation", "AppKit", "CoreData"]

    @Test("Writes the output of the images mapped into this process", arguments: frameworkNames)
    func writeLoadedImage(frameworkName: String) async throws {
        let path = "/System/Library/Frameworks/\(frameworkName).framework/\(frameworkName)"
        _ = try #require(dlopen(path, RTLD_NOW), "cannot load \(path)")
        let machO = try #require(MachOImage(name: frameworkName))
        try await Self.writeOutput(of: machO, imagePath: machO.imagePath, intoDirectoryNamed: frameworkName)
    }

    @Test("Writes the output of Foundation read from the dyld cache file")
    func writeDyldCacheFile() async throws {
        let cacheURL = try #require(DyldCache.host?.url)
        let machO = try #require(try DyldCache(url: cacheURL).machOFile(by: .name("Foundation")))
        try await Self.writeOutput(of: machO, imagePath: machO.imagePath, intoDirectoryNamed: "Foundation-DyldCacheFile")
    }

    // MARK: - Writing

    private static func writeOutput<MachO: ObjCMetadataSource>(
        of machO: MachO,
        imagePath: String,
        intoDirectoryNamed directoryName: String
    ) async throws {
        let outputDirectoryURL = try #require(PrintOutputSnapshotDirectory.url).appendingPathComponent(directoryName, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDirectoryURL, withIntermediateDirectories: true)

        let eventRecorder = EventTextRecorder()
        let indexer = ObjCInterfaceIndexer(machO: machO, imagePath: imagePath, eventHandler: eventRecorder.record)
        try await indexer.prepare()
        let builder = ObjCInterfaceBuilder(indexer: indexer, machO: machO)

        let classNames = indexer.classNames.sorted()
        let protocolNames = indexer.protocolNames.sorted()
        let categoryNames = indexer.categoryNames.sorted()
        let structNames = indexer.structNames.sorted()
        let unionNames = indexer.unionNames.sorted()
        try #require(!classNames.isEmpty)

        var names = ""
        for (kind, kindNames) in [("class", classNames), ("protocol", protocolNames), ("category", categoryNames), ("struct", structNames), ("union", unionNames)] {
            for name in kindNames {
                names += "\(kind) \(name)\n"
            }
        }
        try write(names, to: outputDirectoryURL.appendingPathComponent("names.txt"))
        try write(eventRecorder.text, to: outputDirectoryURL.appendingPathComponent("events.txt"))

        for (fileName, options) in [("headers-default.txt", ObjCGenerationOptions.default), ("headers-every-switch.txt", everySwitchOn)] {
            var headers = ""
            for name in classNames {
                headers += entry("class", name, builder.classInterface(named: name, options: options)?.string)
            }
            for name in protocolNames {
                headers += entry("protocol", name, builder.protocolInterface(named: name, options: options)?.string)
            }
            for name in categoryNames {
                headers += entry("category", name, builder.categoryInterface(uniqueName: name, options: options)?.string)
            }
            try write(headers, to: outputDirectoryURL.appendingPathComponent(fileName))
        }

        var markedHeaders = ""
        for name in classNames {
            markedHeaders += entry("class", name, builder.markedClassInterface(named: name).map { markedText(of: $0) })
        }
        for name in protocolNames {
            markedHeaders += entry("protocol", name, builder.markedProtocolInterface(named: name).map { markedText(of: $0) })
        }
        for name in categoryNames {
            markedHeaders += entry("category", name, builder.markedCategoryInterface(uniqueName: name).map { markedText(of: $0) })
        }
        try write(markedHeaders, to: outputDirectoryURL.appendingPathComponent("headers-marked.txt"))

        var structsAndUnions = ""
        for name in structNames {
            structsAndUnions += entry("struct", name, builder.structInterface(named: name)?.string)
        }
        for name in unionNames {
            structsAndUnions += entry("union", name, builder.unionInterface(named: name)?.string)
        }
        try write(structsAndUnions, to: outputDirectoryURL.appendingPathComponent("structs-and-unions.txt"))

        let snapshotDocument = ObjCAPISnapshotDocument(snapshot: ObjCAPISnapshotBuilder(indexer: indexer).snapshot())
        try snapshotDocument.encoded().write(to: outputDirectoryURL.appendingPathComponent("api-snapshot.json"))
    }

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

    private static func entry(_ kind: String, _ name: String, _ text: String?) -> String {
        "=== \(kind) \(name)\n\(text ?? "<nil>")\n"
    }

    /// A marked rendering's text, then one line per region and per condition.
    private static func markedText(of rendering: SemanticString) -> String {
        let separated = rendering.frozen().separatingVisibilityRegions()
        var text = separated.text.string + "\n--- regions\n"
        for region in separated.regions.regions {
            text += "\(region.utf8Offset) \(region.utf8Length) \(region.conditionIndex)\n"
        }
        text += "--- conditions\n"
        for condition in separated.regions.conditions {
            text += condition.alternatives.map { requirements in
                requirements.map { "\($0.isEnabled ? "+" : "-")\($0.option)" }.joined(separator: " ")
            }.joined(separator: " | ") + "\n"
        }
        return text
    }

    private static func write(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url)
    }
}

/// The events `prepare()` emits, one line each, in arrival order.
private final class EventTextRecorder: @unchecked Sendable {
    private let lock = NSLock()

    private var lines: [String] = []

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return lines.joined(separator: "\n") + "\n"
    }

    func record(_ event: ObjCIndexingEvent) {
        let line = String(describing: event)
        lock.lock()
        lines.append(line)
        lock.unlock()
    }
}

/// The directory named by `MACHOOBJCSECTION_PRINT_OUTPUT_SNAPSHOT_DIRECTORY`,
/// `nil` when it is not set. Outside the suite, which a trait of its own
/// cannot refer to.
private enum PrintOutputSnapshotDirectory {
    static var url: URL? {
        guard let path = ProcessInfo.processInfo.environment["MACHOOBJCSECTION_PRINT_OUTPUT_SNAPSHOT_DIRECTORY"], !path.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }
}
