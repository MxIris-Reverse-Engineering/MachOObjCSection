import Testing
import Foundation
import MachOKit
import ObjCDump
import Semantic
@testable import ObjCDeclarationRendering

/// An object type encodes its class and protocols in one quoted name:
/// `NSObject<NSCopying><NSCoding> *` is `@"NSObject<NSCopying><NSCoding>"`.
/// The name comes out of the binary, so it can also be anything at all.
@Suite("Object type names")
struct ObjectTypeNameRenderingTests {
    private static func makeContext() throws -> ObjCRenderingContext<MachOImage> {
        ObjCRenderingContext(machO: try #require(MachOImage(name: "Foundation")))
    }

    private static func renderedIvar(typeEncoding: String) throws -> String {
        ObjCIvarInfo(name: "_value", typeEncoding: typeEncoding, offset: 8)
            .semanticString(using: try makeContext())
            .string
    }

    @Test("A class with one protocol keeps both names")
    func classWithOneProtocol() throws {
        #expect(try Self.renderedIvar(typeEncoding: #"@"NSObject<NSCopying>""#) == "NSObject<NSCopying> *_value;")
    }

    @Test("A class with several protocols keeps every protocol name whole")
    func classWithSeveralProtocols() throws {
        #expect(
            try Self.renderedIvar(typeEncoding: #"@"NSObject<NSCopying><NSCoding><NSSecureCoding>""#)
                == "NSObject<NSCopying, NSCoding, NSSecureCoding> *_value;"
        )
    }

    @Test("A name with `>` before `<` renders without stopping the process")
    func misorderedAngleBracketsDoNotTrap() async {
        await #expect(processExitsWith: .success) {
            let context = ObjCRenderingContext(machO: try #require(MachOImage(name: "Foundation")))
            _ = ObjCIvarInfo(name: "_value", typeEncoding: #"@"A>B<C""#, offset: 8).semanticString(using: context).string
        }
    }

    @Test("A name with `>` before `<` prints as the class name it is")
    func misorderedAngleBracketsPrintAsAClassName() throws {
        #expect(try Self.renderedIvar(typeEncoding: #"@"A>B<C""#) == "A>B<C *_value;")
    }
}
