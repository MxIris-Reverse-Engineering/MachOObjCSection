import Testing
import Foundation
import MachOKit
@testable import MachOObjCSection

/// An ivar whose offset variable lies in zero-filled memory. The Swift compiler
/// writes no offset for a field behind one whose size another module may change,
/// and leaves the variable to the runtime: zero, in memory the file keeps no bytes
/// of. Its address was turned into a place in the file all the same, in whatever
/// segment comes next, and the bytes there printed as the offset — for 226 of the
/// 6,156 ivars of Xcode 27.2's IDEFoundation.
struct ZeroFilledIvarOffsetTests {
    @Test func anOffsetTheRuntimeFillsInReadsAsZero() throws {
        let workingDirectory = try SuppliedClassFixture.makeWorkingDirectory(named: "ZeroFilledIvarOffset")
        let sourceURL = workingDirectory.appendingPathComponent("Owner.swift")
        let libraryURL = workingDirectory.appendingPathComponent("libOwner.dylib")
        try """
        import Foundation
        public final class Owner: NSObject { var first = 1; var identifier = UUID(); var last = 2 }
        """.write(to: sourceURL, atomically: true, encoding: .utf8)
        // A segment of nothing but zero-filled memory, or the variables could lie in
        // the rest of a page the file does hold, as zeros.
        try SuppliedClassFixture.run(
            ["swiftc", "-emit-library", "-module-name", "Owner", "-swift-version", "5", "-target", "arm64-apple-macosx14.0"]
                + ["__bss", "__common"].flatMap { ["-rename_section", "__DATA", $0, "__ZEROES", $0].flatMap { ["-Xlinker", $0] } }
                + [sourceURL.path, "-o", libraryURL.path]
        )
        let machO = try MachOFile(url: libraryURL)
        let zeroes = try #require(machO.segments64.first { $0.segmentName == "__ZEROES" })
        try #require(zeroes.fileSize == 0)
        let offsetVariable = try #require(machO.symbols.first { $0.name.hasSuffix("4lastSivpWvd") })
        try #require(zeroes.virtualMemoryAddress ..< zeroes.virtualMemoryAddress + zeroes.virtualMemorySize ~= offsetVariable.offset, "the variable is not zero-filled")

        let owner = try #require(machO.objc.classes64?.first)
        let ivars = try #require(owner.classROData(in: machO)?.ivarList(in: machO)?.ivars(in: machO))
        #expect(ivars.map { $0.name(in: machO) } == ["first", "identifier", "last"])
        #expect(ivars.map { $0.offset(in: machO) } == [8, 0, 0])
    }
}
