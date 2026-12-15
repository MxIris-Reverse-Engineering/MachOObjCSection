import Foundation
import MachOKit
import MachOObjCSection
import ObjCDump
import ObjCMetadataSource
import ObjCTypeDecodeKit

/// Field names of C structs and unions, read from the type encodings of
/// Objective-C instance variables — the only encodings that name fields —
/// for a definition whose own encodings name none.
///
/// A method's or a property's type encoding spells a struct without field
/// names (`{CGPoint=dd}`), an instance variable's spells it with them
/// (`{CGPoint="x"d"y"d}`). An image that only passes a struct to methods
/// therefore lists it with unnamed fields, while another image that stores
/// one in an instance variable names them. This index collects the named
/// definitions of any number of images and answers, for an unnamed one, the
/// names its tag and layout are seen with.
///
/// ## What is collected
///
/// Every struct or union in an instance variable's encoding that has a tag,
/// at least one field, a name for every field and not only bit fields —
/// nested ones included: the walk goes into fields, array elements, pointees
/// and modified types. Definitions are grouped by kind, tag and layout (see
/// ``namedFields(for:)``); within a group the index counts each set of
/// top-level field names and, under it, each complete spelling of the
/// fields, nested names and object class names included.
///
/// Methods and properties are not read: their encodings name no fields.
///
/// ## Merging
///
/// ``merge(_:)`` adds the counts of another index, so harvesting two
/// sequences of images separately and merging the results equals one
/// harvest over both, whatever the order. That lets a caller read the
/// images of a dyld shared cache in chunks on several tasks.
public struct ObjCFieldNameIndex: Sendable, Equatable {
    /// What a definition is matched by: whether it is a union, its tag, and
    /// the layout of its fields.
    struct RecordKey: Hashable, Sendable {
        let isUnion: Bool

        let tag: String

        /// The fields with every name, object class name and block signature
        /// removed, and every pointee struct or union reduced to its tag.
        let layout: [ObjCField]
    }

    /// Record → top-level field names → complete fields → occurrences.
    private(set) var occurrenceCountsByRecord: [RecordKey: [[String]: [[ObjCField]: Int]]] = [:]

    /// An index that names nothing.
    public init() {}

    /// Reads the instance variables of every class of `images`.
    public init<MachO: ObjCMetadataSource>(harvestingInstanceVariablesOf images: some Sequence<MachO>) {
        for image in images {
            harvestInstanceVariables(of: image)
        }
    }

    /// Whether the index names nothing.
    public var isEmpty: Bool {
        occurrenceCountsByRecord.isEmpty
    }

    // MARK: - Harvesting

    /// Adds what the instance variables of `image`'s classes name.
    ///
    /// Each class is taken once, also when it is on both the class list and
    /// the non-lazy class list, as ``ObjCInterfaceIndexer`` takes it. A class
    /// realized in this process is read through its `class_rw_t`, the way
    /// ``ObjCMetadataSource`` reads class information.
    public mutating func harvestInstanceVariables<MachO: ObjCMetadataSource>(of image: MachO) {
        var seenClassOffsets: Set<Int> = []
        for objcClass in image.objc.classes64.orEmpty + image.objc.nonLazyClasses64.orEmpty
            where seenClassOffsets.insert(objcClass.offset).inserted {
            harvestInstanceVariables(of: objcClass, in: image)
        }
        for objcClass in image.objc.classes32.orEmpty + image.objc.nonLazyClasses32.orEmpty
            where seenClassOffsets.insert(objcClass.offset).inserted {
            harvestInstanceVariables(of: objcClass, in: image)
        }
    }

    /// Adds what `other` read, as if this index had read its images too.
    public mutating func merge(_ other: ObjCFieldNameIndex) {
        for (recordKey, otherSpellingsByNames) in other.occurrenceCountsByRecord {
            for (fieldNames, otherCountsBySpelling) in otherSpellingsByNames {
                for (spelling, count) in otherCountsBySpelling {
                    occurrenceCountsByRecord[recordKey, default: [:]][fieldNames, default: [:]][spelling, default: 0] += count
                }
            }
        }
    }

    private mutating func harvestInstanceVariables<Class: ObjCClassProtocol, MachO: ObjCMetadataSource>(
        of objcClass: Class,
        in image: MachO
    ) {
        for encoding in Self.instanceVariableTypeEncodings(of: objcClass, in: image) {
            harvestInstanceVariable(encoding: encoding)
        }
    }

    /// Adds the named definitions in one instance variable's type encoding.
    ///
    /// An encoding without a quote or without a brace or parenthesis holds no
    /// named struct or union and is not decoded at all.
    mutating func harvestInstanceVariable(encoding: String) {
        let bytes = encoding.utf8
        guard bytes.contains(UInt8(ascii: "\"")),
              bytes.contains(where: { $0 == UInt8(ascii: "{") || $0 == UInt8(ascii: "(") }),
              let type = ObjCTypeDecoder.decode(encoding)
        else { return }
        harvestInstanceVariable(type: type)
    }

    /// Adds the named definitions in one instance variable's decoded type.
    mutating func harvestInstanceVariable(type: ObjCType) {
        switch type {
        case .struct(let tag, let fields):
            harvestDefinition(isUnion: false, tag: tag, fields: fields)
        case .union(let tag, let fields):
            harvestDefinition(isUnion: true, tag: tag, fields: fields)
        case .pointer(let pointee):
            harvestInstanceVariable(type: pointee)
        case .array(let element, _):
            harvestInstanceVariable(type: element)
        case .modified(_, let modifiedType):
            harvestInstanceVariable(type: modifiedType)
        default:
            break
        }
    }

    private mutating func harvestDefinition(isUnion: Bool, tag: String?, fields: [ObjCField]?) {
        guard let fields else { return }
        for field in fields {
            harvestInstanceVariable(type: field.type)
        }
        let fieldNames = fields.compactMap(\.name)
        guard fieldNames.count == fields.count,
              let recordKey = Self.recordKey(isUnion: isUnion, tag: tag, fields: fields)
        else { return }
        occurrenceCountsByRecord[recordKey, default: [:]][fieldNames, default: [:]][fields, default: 0] += 1
    }

    // MARK: - Lookup

    /// The fields of `type`, a struct or union with a tag, as the one set of
    /// names its tag and layout are seen with names them; `nil` when `type`
    /// has no tag or only bit fields, no definition matches, or more than one
    /// set of names does.
    ///
    /// A definition matches when it is of the same kind and tag and has the
    /// same layout: the same fields once every field name and object class
    /// name, every block signature and the fields of every pointee struct or
    /// union are removed. Array sizes, modifiers and bit widths count.
    ///
    /// Under the one set of names, the complete spelling seen most often is
    /// returned — nested names and object class names included — and among
    /// spellings seen equally often the one whose encoding sorts first, so the
    /// answer does not depend on the order the images were read in.
    public func namedFields(for type: ObjCType) -> [ObjCField]? {
        let recordKey: RecordKey?
        switch type {
        case .struct(let tag, let fields):
            recordKey = Self.recordKey(isUnion: false, tag: tag, fields: fields)
        case .union(let tag, let fields):
            recordKey = Self.recordKey(isUnion: true, tag: tag, fields: fields)
        default:
            recordKey = nil
        }
        guard let recordKey,
              let spellingsByNames = occurrenceCountsByRecord[recordKey],
              spellingsByNames.count == 1,
              let countsBySpelling = spellingsByNames.values.first
        else { return nil }

        var chosenSpelling: (fields: [ObjCField], count: Int, encoding: String?)?
        for (spelling, count) in countsBySpelling {
            guard let current = chosenSpelling else {
                chosenSpelling = (spelling, count, nil)
                continue
            }
            if count > current.count {
                chosenSpelling = (spelling, count, nil)
            } else if count == current.count {
                let currentEncoding = current.encoding ?? Self.tieBreakingEncoding(tag: recordKey.tag, fields: current.fields)
                let candidateEncoding = Self.tieBreakingEncoding(tag: recordKey.tag, fields: spelling)
                chosenSpelling = candidateEncoding < currentEncoding
                    ? (spelling, count, candidateEncoding)
                    : (current.fields, current.count, currentEncoding)
            }
        }
        return chosenSpelling?.fields
    }

    private static func tieBreakingEncoding(tag: String, fields: [ObjCField]) -> String {
        ObjCType.struct(name: tag, fields: fields).encoded()
    }

    // MARK: - Layout

    /// The key of a definition, or `nil` for one without a tag, without
    /// fields, or with bit fields only — none of which is ever named from
    /// elsewhere.
    static func recordKey(isUnion: Bool, tag: String?, fields: [ObjCField]?) -> RecordKey? {
        guard let tag, let fields, !fields.isEmpty,
              !fields.allSatisfy({ $0.bitWidth != nil })
        else { return nil }
        return RecordKey(isUnion: isUnion, tag: tag, layout: fields.map(layout(of:)))
    }

    static func layout(of field: ObjCField) -> ObjCField {
        ObjCField(type: layout(of: field.type), name: nil, bitWidth: field.bitWidth)
    }

    /// `type` with every field name and object class name removed, every
    /// block signature dropped and every pointee struct or union reduced to
    /// its tag: two encodings of one memory layout give the same value.
    static func layout(of type: ObjCType) -> ObjCType {
        switch type {
        case .struct(let tag, let fields):
            return .struct(name: tag, fields: fields?.map(layout(of:)))
        case .union(let tag, let fields):
            return .union(name: tag, fields: fields?.map(layout(of:)))
        case .object:
            return .object(name: nil)
        case .block:
            return .block(return: nil, args: nil)
        case .pointer(let pointee):
            switch pointee {
            case .struct(let tag, _):
                return .pointer(type: .struct(name: tag, fields: nil))
            case .union(let tag, _):
                return .pointer(type: .union(name: tag, fields: nil))
            default:
                return .pointer(type: layout(of: pointee))
            }
        case .array(let element, let size):
            return .array(type: layout(of: element), size: size)
        case .modified(let modifier, let modifiedType):
            return .modified(modifier, type: layout(of: modifiedType))
        default:
            return type
        }
    }

    // MARK: - Reading Instance Variables

    /// The type encodings of `objcClass`'s instance variables, read straight
    /// off its instance variable list: nothing else of the class is parsed.
    private static func instanceVariableTypeEncodings<Class: ObjCClassProtocol, MachO: ObjCMetadataSource>(
        of objcClass: Class,
        in image: MachO
    ) -> [String] {
        if let machOFile = image as? MachOFile {
            guard let instanceVariables = objcClass.classROData(in: machOFile)?
                .ivarList(in: machOFile)?
                .ivars(in: machOFile)
            else { return [] }
            return instanceVariables.compactMap { $0.type(in: machOFile) }
        }
        if let machOImage = image as? MachOImage {
            guard let instanceVariables = readOnlyData(of: objcClass, in: machOImage)?
                .ivarList(in: machOImage)?
                .ivars(in: machOImage)
            else { return [] }
            return instanceVariables.compactMap { $0.type(in: machOImage) }
        }
        // A source of another kind: the full class information, which costs
        // the methods and properties too.
        return image.objcClassInfo(of: objcClass, options: .headerDump)?.ivars.map(\.typeEncoding) ?? []
    }

    /// The `class_ro_t` of a class in this process. Once the runtime realizes
    /// a class its `data()` points at a `class_rw_t`, which holds the
    /// `class_ro_t` directly or through its `class_rw_ext_t`.
    private static func readOnlyData<Class: ObjCClassProtocol>(
        of objcClass: Class,
        in machOImage: MachOImage
    ) -> Class.ClassROData? {
        if let readOnlyData = objcClass.classROData(in: machOImage) {
            return readOnlyData
        }
        guard let readWriteData = objcClass.classRWData(in: machOImage) else { return nil }
        if let readOnlyData = readWriteData.classROData(in: machOImage) {
            return readOnlyData
        }
        return readWriteData.ext(in: machOImage)?.classROData(in: machOImage)
    }
}
