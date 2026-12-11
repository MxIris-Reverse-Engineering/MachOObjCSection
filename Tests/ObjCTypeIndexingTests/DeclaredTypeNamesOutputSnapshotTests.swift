#if os(macOS)

import Foundation
import MachOKit
import Testing
import ObjCMetadataSource
internal import MachOKitExtensions
@testable import ObjCTypeIndexing

/// Writes the names `ObjCDeclaredTypeNames` gives for a fixed set of images
/// into the directory `ObjCInterfaceTests`' print output snapshot writes to,
/// as `type-names.txt` in each image's subdirectory, sorted. Runs only when
/// `MACHOOBJCSECTION_PRINT_OUTPUT_SNAPSHOT_DIRECTORY` is set. A file read off
/// disk is no `Sendable` source, so only the images mapped into this process
/// are written; the names of the dyld cache file's Foundation are in that
/// snapshot's `names.txt`.
@Suite(
    "Declared type names output snapshot",
    .serialized,
    .enabled(if: DeclaredTypeNamesSnapshotDirectory.url != nil)
)
struct DeclaredTypeNamesOutputSnapshotTests {
    @Test("Writes the type names of the images mapped into this process", arguments: ["Foundation", "AppKit", "CoreData"])
    func writeLoadedImage(frameworkName: String) async throws {
        let path = "/System/Library/Frameworks/\(frameworkName).framework/\(frameworkName)"
        _ = try #require(dlopen(path, RTLD_NOW), "cannot load \(path)")
        let machO = try #require(MachOImage(name: frameworkName))
        try await Self.write(ObjCDeclaredTypeNames(machO: machO, imagePath: machO.imagePath), intoDirectoryNamed: frameworkName)
    }

    private static func write<MachO: ObjCMetadataSource & Sendable>(_ source: ObjCDeclaredTypeNames<MachO>, intoDirectoryNamed directoryName: String) async throws {
        let outputDirectoryURL = try #require(DeclaredTypeNamesSnapshotDirectory.url).appendingPathComponent(directoryName, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDirectoryURL, withIntermediateDirectories: true)
        let names = try await source.declaredTypeNames().sorted()
        try #require(!names.isEmpty)
        try Data((names.joined(separator: "\n") + "\n").utf8).write(to: outputDirectoryURL.appendingPathComponent("type-names.txt"))
    }
}

/// The directory named by `MACHOOBJCSECTION_PRINT_OUTPUT_SNAPSHOT_DIRECTORY`,
/// `nil` when it is not set. Outside the suite, which a trait of its own
/// cannot refer to.
private enum DeclaredTypeNamesSnapshotDirectory {
    static var url: URL? {
        guard let path = ProcessInfo.processInfo.environment["MACHOOBJCSECTION_PRINT_OUTPUT_SNAPSHOT_DIRECTORY"], !path.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }
}

#endif
