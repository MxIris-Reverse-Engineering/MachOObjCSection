import Testing
import Foundation
import MachOKit
@testable import MachOObjCSection

/// A small Objective-C dylib, compiled once per process and then damaged in
/// one place for each test: what a truncated download, a hand-edited binary or
/// a fuzzer hands the readers.
///
/// It is linked with `LC_DYLD_INFO_ONLY` rather than chained fixups, so every
/// pointer slot holds the unslid address it points to and a test can repoint
/// one by writing an address into it.
enum MalformedFixture {
    static let source = """
    #import <Foundation/Foundation.h>

    __attribute__((visibility("hidden")))
    @interface MalformedBase : NSObject
    @end
    @implementation MalformedBase
    @end

    __attribute__((visibility("hidden")))
    @interface MalformedChild : MalformedBase {
        long field;
    }
    @property (nonatomic) long value;
    - (void)firstMethod;
    - (void)secondMethod;
    @end
    @implementation MalformedChild
    - (void)firstMethod {}
    - (void)secondMethod {}
    @end
    """

    private enum WorkingDirectoryCleanup {
        nonisolated(unsafe) static var directories: [URL] = []
        static let registration: Void = {
            atexit {
                for directory in WorkingDirectoryCleanup.directories {
                    try? FileManager.default.removeItem(at: directory)
                }
            }
        }()
    }

    private struct CompilationError: Swift.Error, CustomStringConvertible {
        let diagnostics: String
        var description: String { "malformed fixture compilation failed:\n\(diagnostics)" }
    }

    private static func makeWorkingDirectory() throws -> URL {
        let workingDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MalformedFixture-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
        _ = WorkingDirectoryCleanup.registration
        WorkingDirectoryCleanup.directories.append(workingDirectory)
        return workingDirectory
    }

    private static let compilation: Result<URL, any Swift.Error> = Result {
        let workingDirectory = try makeWorkingDirectory()
        let sourceURL = workingDirectory.appendingPathComponent("Fixture.m")
        let libraryURL = workingDirectory.appendingPathComponent("libMalformedFixture.dylib")
        try source.write(to: sourceURL, atomically: true, encoding: .utf8)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = [
            "clang", "-dynamiclib", "-fobjc-arc", "-framework", "Foundation", "-arch", "arm64",
            "-Wl,-no_fixup_chains", "-mmacosx-version-min=11.0",
            sourceURL.path, "-o", libraryURL.path,
        ]
        let standardErrorPipe = Pipe()
        process.standardError = standardErrorPipe
        try process.run()
        // Drain BEFORE waitUntilExit, or a long diagnostic deadlocks both sides.
        let diagnosticsData = standardErrorPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw CompilationError(diagnostics: String(decoding: diagnosticsData, as: UTF8.self))
        }
        return libraryURL
    }

    /// The fixture as the linker wrote it.
    static func intactMachOFile() throws -> MachOFile {
        try machOFile(at: try compilation.get())
    }

    /// The fixture with `damage` applied to its bytes. `damage` reads where
    /// things are from the intact file it is handed.
    static func machOFile(damagedBy damage: (inout Data, MachOFile) throws -> Void) throws -> MachOFile {
        let intactURL = try compilation.get()
        let intact = try machOFile(at: intactURL)
        var bytes = try Data(contentsOf: intactURL)
        try damage(&bytes, intact)
        let damagedURL = try makeWorkingDirectory().appendingPathComponent("libMalformedFixture.dylib")
        try bytes.write(to: damagedURL)
        return try machOFile(at: damagedURL)
    }

    private static func machOFile(at url: URL) throws -> MachOFile {
        switch try MachOKit.loadFromFile(url: url) {
        case .machO(let machO):
            return machO
        case .fat(let fatFile):
            return try #require(try fatFile.machOFiles().first, "\(url.lastPathComponent) has no slice")
        }
    }

    // MARK: - Finding things in the intact file

    static func objCClass(named name: String, in machO: MachOFile) throws -> ObjCClass64 {
        let classes = try #require(machO.objc.classes64, "the fixture has no class list")
        return try #require(
            classes.first { $0.classROData(in: machO)?.name(in: machO) == name },
            "the fixture has no class \(name)"
        )
    }

    /// The unslid address of the byte at `fileOffset`.
    static func address(ofFileOffset fileOffset: Int, in machO: MachOFile) throws -> UInt64 {
        let segment = try #require(
            machO.segments64.first { $0.fileOffset <= fileOffset && fileOffset < $0.fileOffset + $0.fileSize },
            "no segment holds file offset \(fileOffset)"
        )
        return UInt64(segment.virtualMemoryAddress + (fileOffset - segment.fileOffset))
    }

    /// Where the load command region names `name` in a fixed 16-byte field,
    /// as a segment or section name.
    static func loadCommandNameOffset(_ name: String, in bytes: Data) throws -> Int {
        var field = Data(name.utf8)
        field.append(contentsOf: [UInt8](repeating: 0, count: 16 - field.count))
        let range = try #require(bytes.range(of: field, in: 0 ..< min(bytes.count, 0x4000)), "no load command names \(name)")
        return range.lowerBound
    }

    // MARK: - Writing

    static func write<Value: FixedWidthInteger>(_ value: Value, at fileOffset: Int, in bytes: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { valueBytes in
            bytes.replaceSubrange(fileOffset ..< fileOffset + valueBytes.count, with: valueBytes)
        }
    }

    static func read<Value: FixedWidthInteger>(_: Value.Type, at fileOffset: Int, in bytes: Data) -> Value {
        var value: Value = 0
        withUnsafeMutableBytes(of: &value) { valueBytes in
            bytes.copyBytes(to: valueBytes, from: fileOffset ..< fileOffset + valueBytes.count)
        }
        return Value(littleEndian: value)
    }
}
