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
