import Testing
import Foundation
import MachOKit
@testable import MachOObjCSection

/// A relative method list behind zero-filled memory, whose entries name selector
/// references, type encodings and functions in front of it. A relative field counts
/// in memory, where the zero-filled part takes addresses it does not take in the
/// file: added to a file offset it led 256 KB before the target, and the method
/// printed as `- (Unknown);`.
///
/// Two libraries of one source, one linked the usual way; the list has to read the
/// same in both.
struct LateSegmentMethodListTests {
    private struct CompilationError: Swift.Error, CustomStringConvertible {
        let diagnostics: String
        var description: String { "fixture compilation failed:\n\(diagnostics)" }
    }

    private static let source = """
    #import <Foundation/Foundation.h>
    char zeroFilledMemory[0x40000];
    @interface Walker : NSObject
    - (int)walk:(int)distance;
    - (void)rest;
    @end
    @implementation Walker
    - (int)walk:(int)distance { return distance * 3; }
    - (void)rest { zeroFilledMemory[0] = 1; }
    @end
    """

    private static func machOFile(movesMethodLists: Bool) throws -> MachOFile {
        let workingDirectory = try SuppliedClassFixture.makeWorkingDirectory(named: "LateSegmentMethodList")
        let sourceURL = workingDirectory.appendingPathComponent("Walker.m")
        let libraryURL = workingDirectory.appendingPathComponent("libWalker.dylib")
        try source.write(to: sourceURL, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = [
            "clang", "-dynamiclib", "-fobjc-arc", "-framework", "Foundation", "-arch", "arm64", "-mmacosx-version-min=14.0",
        ] + (movesMethodLists ? ["-Wl,-rename_section,__TEXT,__objc_methlist,__RODATA,__objc_methlist"] : []) + [sourceURL.path, "-o", libraryURL.path]
        let standardErrorPipe = Pipe()
        process.standardError = standardErrorPipe
        try process.run()
        let diagnosticsData = standardErrorPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw CompilationError(diagnostics: String(decoding: diagnosticsData, as: UTF8.self))
        }
        return try MachOFile(url: libraryURL)
    }

    private struct Method: Hashable {
        let name: String
        let types: String
        let implementationSymbol: String?
    }

    private static func methods(of machO: MachOFile) throws -> Set<Method> {
        let walker = try #require(machO.objc.classes64?.first)
        let list = try #require(walker.classROData(in: machO)?.methodList(in: machO))
        try #require(list.listKind != .pointer)
        // The library is linked at zero: the offset of a function is its address.
        let symbolNames = Dictionary(machO.symbols.map { (UInt64($0.offset), $0.name) }, uniquingKeysWith: { first, _ in first })
        return Set(list.methods(in: machO).map { Method(name: $0.name, types: $0.types, implementationSymbol: symbolNames[$0.imp]) })
    }

    private static let expected: Set<Method> = [
        Method(name: "walk:", types: "i20@0:8i16", implementationSymbol: "-[Walker walk:]"),
        Method(name: "rest", types: "v16@0:8", implementationSymbol: "-[Walker rest]"),
    ]

    @Test(arguments: [false, true])
    func aMethodListReadsTheSameWhereverItLies(movesMethodLists: Bool) throws {
        let machO = try Self.machOFile(movesMethodLists: movesMethodLists)
        if movesMethodLists {
            let late = try #require(machO.segments64.first { $0.segmentName == "__RODATA" })
            #expect(late.virtualMemoryAddress != late.fileOffset, "the segment is not displaced, so this shows nothing")
        }
        #expect(try Self.methods(of: machO) == Self.expected)
    }
}
