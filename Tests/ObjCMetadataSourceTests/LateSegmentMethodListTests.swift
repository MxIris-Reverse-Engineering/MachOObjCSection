import Testing
import Foundation
import MachOKit
@testable import MachOObjCSection

/// Objective-C metadata behind zero-filled memory, which takes addresses and no
/// bytes of the file: past it, how far a target lies from the image's start is no
/// longer where it lies in the file.
///
/// - A relative method list's fields count in memory. Added to a file offset they
///   led 256 KB before the target, and the method printed as `- (Unknown);`.
/// - A pointer's rebase answers the distance from the image's start. An executable
///   starts at 4 GB, behind an unmapped segment covering every such distance, which
///   answered it back as the file offset, and no class of it could be read.
///
/// One source linked in every combination; each has to read like the usual one.
struct LateSegmentMethodListTests {
    enum ImageKind: CaseIterable {
        case library, executable
    }

    enum LateSections: CaseIterable {
        case none, methodLists, names, all

        var sectionNames: [String] {
            let names = ["__objc_methname", "__objc_classname", "__objc_methtype"]
            return switch self {
            case .none: []
            case .methodLists: ["__objc_methlist"]
            case .names: names
            case .all: ["__objc_methlist"] + names
            }
        }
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
    int main(void) { return [[Walker new] walk:0]; }
    """

    private static func machOFile(_ kind: ImageKind, late: LateSections) throws -> MachOFile {
        let workingDirectory = try SuppliedClassFixture.makeWorkingDirectory(named: "LateSegmentMethodList")
        let sourceURL = workingDirectory.appendingPathComponent("Walker.m")
        let imageURL = workingDirectory.appendingPathComponent("Walker")
        try source.write(to: sourceURL, atomically: true, encoding: .utf8)
        try SuppliedClassFixture.run(
            ["clang", "-fobjc-arc", "-framework", "Foundation", "-arch", "arm64", "-mmacosx-version-min=14.0"]
                + (kind == .library ? ["-dynamiclib"] : [])
                + late.sectionNames.map { "-Wl,-rename_section,__TEXT,\($0),__RODATA,\($0)" }
                + [sourceURL.path, "-o", imageURL.path]
        )
        return try MachOFile(url: imageURL)
    }

    private struct Method: Hashable {
        let name: String
        let types: String
        let implementationSymbol: String?
    }

    private static let expected: Set<Method> = [
        Method(name: "walk:", types: "i20@0:8i16", implementationSymbol: "-[Walker walk:]"),
        Method(name: "rest", types: "v16@0:8", implementationSymbol: "-[Walker rest]"),
    ]

    @Test(arguments: ImageKind.allCases, LateSections.allCases)
    func aClassReadsTheSameWhereverItsMetadataLies(kind: ImageKind, late: LateSections) throws {
        let machO = try Self.machOFile(kind, late: late)
        let startAddress = try #require(machO.loadCommands.text64).virtualMemoryAddress
        if late != .none {
            let segment = try #require(machO.segments64.first { $0.segmentName == "__RODATA" })
            #expect(segment.virtualMemoryAddress - startAddress != segment.fileOffset, "the segment is not displaced, so this shows nothing")
        }

        let walker = try #require(machO.objc.classes64?.first)
        let data = try #require(walker.classROData(in: machO))
        #expect(data.name(in: machO) == "Walker")

        let list = try #require(data.methodList(in: machO))
        try #require(list.listKind != .pointer)
        // The code lies in the first segment, where both ways of counting agree.
        let symbolNames = Dictionary(machO.symbols.map { ($0.offset - startAddress, $0.name) }, uniquingKeysWith: { first, _ in first })
        let methods = try #require(list.methods(in: machO)).map { Method(name: $0.name, types: $0.types, implementationSymbol: symbolNames[Int($0.imp)]) }
        #expect(Set(methods) == Self.expected)
    }
}
