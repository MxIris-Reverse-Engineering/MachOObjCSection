import Testing
import Foundation
import MachOKit
import ObjCDump
import Semantic
@testable import ObjCDeclarationRendering

/// `c` (`char`) is how Objective-C encodes `BOOL` on the platforms where it is
/// a `signed char`, so an ivar of that encoding prints as `BOOL`, the way
/// class-dump prints it. `C` is `unsigned char` — `uint8_t` and every other
/// byte-sized flag or buffer — and `BOOL` is never that: it has to print as
/// what it is, exactly as an argument of the same type already does.
@Suite("Byte-sized ivars")
struct ByteIvarRenderingTests {
    private static func makeContext(
        cTypeReplacements: [ObjCPrimitiveTypePattern: String] = [:]
    ) throws -> ObjCRenderingContext<MachOImage> {
        ObjCRenderingContext(
            machO: try #require(MachOImage(name: "Foundation")),
            cTypeReplacements: cTypeReplacements
        )
    }

    @Test("A char ivar prints as BOOL")
    func charIvarPrintsAsBool() throws {
        let ivar = ObjCIvarInfo(name: "_enabled", typeEncoding: "c", offset: 8)

        #expect(ivar.semanticString(using: try Self.makeContext()).string == "BOOL _enabled;")
    }

    @Test("An unsigned char ivar prints as unsigned char")
    func unsignedCharIvarPrintsAsUnsignedChar() throws {
        let ivar = ObjCIvarInfo(name: "_flags", typeEncoding: "C", offset: 8)

        #expect(ivar.semanticString(using: try Self.makeContext()).string == "unsigned char _flags;")
    }

    @Test("An unsigned char ivar takes the C type replacement")
    func unsignedCharIvarTakesReplacement() throws {
        let ivar = ObjCIvarInfo(name: "_flags", typeEncoding: "C", offset: 8)
        let context = try Self.makeContext(cTypeReplacements: [.uchar: "uint8_t"])

        #expect(ivar.semanticString(using: context).string == "uint8_t _flags;")
    }
}
