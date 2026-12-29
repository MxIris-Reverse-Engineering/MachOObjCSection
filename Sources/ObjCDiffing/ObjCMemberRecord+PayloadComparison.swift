extension ObjCMemberRecord {
    /// Whether the two records, matched by identity, say the same about their
    /// member: whether no `.modified` is to be reported.
    ///
    /// The payload keys are compared as they are, except that `BOOL` equals
    /// `BOOL` across architectures. It is a `signed char` on x86_64 macOS and
    /// Mac Catalyst and a C `bool` on arm64, so the same declaration is encoded
    /// `c` in one build and `B` in the other; compared as text, the step from
    /// macOS 10.15 to 11.0 reported some 21,000 changes of UIKitCore that no
    /// source made. The price is that a member retyped from `BOOL` to `char`
    /// goes unreported.
    ///
    /// The tolerance is here and not in the keys, which are the persisted
    /// format: a baseline written before it compares the same way.
    func hasSamePayload(as other: ObjCMemberRecord) -> Bool {
        payloadKey == other.payloadKey
            || ObjCPayloadComparison.differOnlyInBoolEncoding(payloadKey.rawValue, other.payloadKey.rawValue)
    }
}

/// Reads two payload keys side by side, telling the places where a type is
/// encoded from the names between them.
private enum ObjCPayloadComparison {
    /// What the next byte belongs to.
    private enum Position {
        /// A type encoding, where `c` and `B` are types.
        case type
        /// A quoted class, protocol or field name.
        case quotedName
        /// The name of a struct or union, up to its `=` or, for one that lists
        /// no fields, up to `closingDelimiter`. A C++ name may hold any other
        /// delimiter: `{(anonymous namespace)::Flags=q}`.
        case aggregateName(closingDelimiter: UInt8)
        /// A property's attributes after its type.
        case propertyAttributes
    }

    private static let typeEncodingPrefix = "enc:"
    private static let propertyTypePrefix = "attr:T"

    static func differOnlyInBoolEncoding(_ payload: String, _ otherPayload: String) -> Bool {
        let isProperty = payload.hasPrefix(propertyTypePrefix)
        guard isProperty || payload.hasPrefix(typeEncodingPrefix) else { return false }
        guard payload.utf8.count == otherPayload.utf8.count else { return false }

        // Skipped below: the `c` of `enc:` is no type.
        let prefixLength = (isProperty ? propertyTypePrefix : typeEncodingPrefix).utf8.count
        guard payload.utf8.prefix(prefixLength).elementsEqual(otherPayload.utf8.prefix(prefixLength)) else { return false }

        var position = Position.type
        var aggregateDepth = 0
        for (byte, otherByte) in zip(payload.utf8.dropFirst(prefixLength), otherPayload.utf8.dropFirst(prefixLength)) {
            if byte != otherByte {
                guard case .type = position, isBool(byte), isBool(otherByte) else { return false }
                continue
            }
            switch position {
            case .type:
                switch byte {
                case UInt8(ascii: "\""):
                    position = .quotedName
                case UInt8(ascii: "{"):
                    aggregateDepth += 1
                    position = .aggregateName(closingDelimiter: UInt8(ascii: "}"))
                case UInt8(ascii: "("):
                    aggregateDepth += 1
                    position = .aggregateName(closingDelimiter: UInt8(ascii: ")"))
                case UInt8(ascii: "}"), UInt8(ascii: ")"):
                    aggregateDepth -= 1
                case UInt8(ascii: ",") where isProperty && aggregateDepth == 0:
                    position = .propertyAttributes
                default:
                    break
                }
            case .quotedName:
                if byte == UInt8(ascii: "\"") { position = .type }
            case .aggregateName(let closingDelimiter):
                if byte == UInt8(ascii: "=") {
                    position = .type
                } else if byte == closingDelimiter {
                    aggregateDepth -= 1
                    position = .type
                }
            case .propertyAttributes:
                break
            }
        }
        return true
    }

    /// Whether `byte` is one of the two encodings of `BOOL`.
    private static func isBool(_ byte: UInt8) -> Bool {
        byte == UInt8(ascii: "c") || byte == UInt8(ascii: "B")
    }
}
