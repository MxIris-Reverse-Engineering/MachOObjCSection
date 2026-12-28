import MachOObjCSection

/// What ``ObjCInterfaceIndexer`` keeps of a protocol in the image's protocol
/// list: enough to list it and parse it again.
///
/// ``ObjCInterfaceIndexer/protocolInfo(forName:in:)`` parses the protocol's
/// members from `objcProtocol` when they are asked for.
public struct ObjCProtocolRecord: @unchecked Sendable {
    /// The protocol's name, the one it is indexed under.
    public let name: String

    /// The protocol record the protocol is read from.
    public let objcProtocol: any ObjCProtocolProtocol

    /// The names of the protocols this one adopts, in declaration order.
    public let adoptedProtocolNames: [String]

    init(
        name: String,
        objcProtocol: any ObjCProtocolProtocol,
        adoptedProtocolNames: [String]
    ) {
        self.name = name
        self.objcProtocol = objcProtocol
        self.adoptedProtocolNames = adoptedProtocolNames
    }
}

extension ObjCProtocolRecord {
    /// Whether a record says that Swift declares its protocol.
    ///
    /// The Swift compiler writes `ProtocolDescriptorFlags::IsSwift`, bit 0,
    /// into `protocol_t.flags` (`emitProtocol` in swift's
    /// `lib/IRGen/GenClass.cpp`), and clang always writes zero there. The
    /// Objective-C runtime leaves bits 0-15 to Swift and uses bits 29-31
    /// itself, as does the shared cache builder for the canonical copies it
    /// makes, so only bit 0 is tested, never the whole word.
    ///
    /// The bit is missing from the copy clang emits for Objective-C code that
    /// reaches a Swift protocol through a `-Swift.h` header. That copy keeps
    /// the protocol's runtime name, so a protocol Swift named itself — the
    /// legacy mangling `_TtP<module><name>_` — is recognized by its name.
    static func isSwiftDefined(name: String, flags: UInt32) -> Bool {
        flags & 1 != 0 || (name.hasPrefix("_TtP") && name.hasSuffix("_"))
    }
}

/// The names Swift source declares protocols by, gathered over every record
/// an image has rather than read off the one kept for a name: Swift and clang
/// name their records of one protocol differently, so the linker keeps both,
/// and either can come last.
struct SwiftDefinedProtocolNameCollector {
    private(set) var names: Set<String> = []

    mutating func collect(name: String, flags: UInt32) {
        if ObjCProtocolRecord.isSwiftDefined(name: name, flags: flags) {
            names.insert(name)
        }
    }
}
