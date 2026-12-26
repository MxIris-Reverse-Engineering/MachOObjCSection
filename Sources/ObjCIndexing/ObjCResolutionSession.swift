import Foundation
import MachOKit
import ObjCDump
import ObjCMetadataSource

/// One batch of printing: the superclasses and protocols
/// ``ObjCInterfaceIndexer`` parsed for it, kept until the session is released.
///
/// The indexer keeps no member of any class, protocol or category; it parses
/// them when they are asked for. Printing many declarations in a row — every
/// class of an image for a search corpus, an API snapshot — parses the same
/// superclasses over and over, `NSObject` and `NSView` for every class that
/// descends from them. A caller printing such a batch makes one session and
/// passes it to every call; the session keeps what it parsed of superclasses
/// and of protocols, and all of it goes when the caller lets the session go.
/// There is no session the indexer keeps by itself: opening one class parses
/// its chain in a few milliseconds, and memory held between batches is what
/// the on-demand parsing exists to give back.
///
/// A class's own information is not kept, only that of the classes it
/// descends from: a batch prints each class once.
///
/// Safe to share between tasks: the parsing happens outside the lock, and a
/// value two tasks parsed at once is stored once, the first one written. The
/// two are equal unless the Swift runtime initialized the class in between:
/// in image mode a class is read as it is in memory, and the runtime rewrites
/// a class whose layout it settles at run time when it first initializes it
/// (see ``ObjCInterfaceIndexer``). A session keeps the first reading for the
/// rest of its batch.
public final class ObjCResolutionSession: @unchecked Sendable {
    /// Which image a record lives in.
    ///
    /// A superclass can live in another image than the class, and record
    /// offsets count from a different origin in each image, so the image is
    /// part of every key.
    enum ImageIdentity: Hashable {
        /// An image mapped into this process, by the address of its header.
        case loadedImage(headerAddress: UInt)

        /// A binary read off disk, by the file and where its header starts.
        case file(path: String, headerStartOffset: Int, headerStartOffsetInCache: Int)

        /// The identity of `source`, `nil` for a kind of source this session
        /// does not know, whose values are then parsed every time, and for a
        /// file opened from bytes in memory, which no path tells from another.
        init?(_ source: some ObjCMetadataSource) {
            if let image = source as? MachOImage {
                self = .loadedImage(headerAddress: UInt(bitPattern: image.ptr))
            } else if let file = source as? MachOFile, let fileURL = file.url {
                self = .file(
                    path: fileURL.path,
                    headerStartOffset: file.headerStartOffset,
                    headerStartOffsetInCache: file.headerStartOffsetInCache
                )
            } else {
                return nil
            }
        }
    }

    /// The record a value was parsed from.
    enum Record: Hashable {
        /// A class object, at its offset.
        case classObject(offset: Int)

        /// A supplied class, by the name it is indexed under in the indexer
        /// identified. Supplied classes can share one `class_ro_t` under
        /// several names, so the name, not the offset, tells them apart.
        case suppliedClass(indexer: ObjectIdentifier, name: String)

        /// A protocol record, at its offset.
        case protocolRecord(offset: Int)
    }

    struct Key: Hashable {
        let image: ImageIdentity

        let record: Record

        /// The key of `record` in `source`, `nil` when `source` has no
        /// identity this session knows.
        init?(record: Record, in source: some ObjCMetadataSource) {
            guard let image = ImageIdentity(source) else { return nil }
            self.image = image
            self.record = record
        }
    }

    private let lock = NSLock()

    private var classInfosByKey: [Key: ObjCClassInfo] = [:]

    private var protocolInfosByKey: [Key: ObjCProtocolInfo] = [:]

    public init() {}

    /// The class information kept under `key`, or what `parse` gives, kept
    /// for the next caller. A `nil` key, or a `nil` parse, keeps nothing.
    func classInfo(forKey key: Key?, parsing parse: () -> ObjCClassInfo?) -> ObjCClassInfo? {
        cachedValue(forKey: key, in: \.classInfosByKey, parsing: parse)
    }

    /// The protocol information kept under `key`, or what `parse` gives, kept
    /// for the next caller. A `nil` key, or a `nil` parse, keeps nothing.
    func protocolInfo(forKey key: Key?, parsing parse: () -> ObjCProtocolInfo?) -> ObjCProtocolInfo? {
        cachedValue(forKey: key, in: \.protocolInfosByKey, parsing: parse)
    }

    /// How many values the session holds, classes and protocols together.
    var cachedValueCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return classInfosByKey.count + protocolInfosByKey.count
    }

    private func cachedValue<Value>(
        forKey key: Key?,
        in storage: ReferenceWritableKeyPath<ObjCResolutionSession, [Key: Value]>,
        parsing parse: () -> Value?
    ) -> Value? {
        guard let key else { return parse() }

        lock.lock()
        let cachedValue = self[keyPath: storage][key]
        lock.unlock()
        if let cachedValue { return cachedValue }

        // Parsed outside the lock, so tasks resolving different records do
        // not wait on each other.
        guard let parsedValue = parse() else { return nil }

        lock.lock()
        defer { lock.unlock() }
        if let storedValue = self[keyPath: storage][key] {
            return storedValue
        }
        self[keyPath: storage][key] = parsedValue
        return parsedValue
    }
}
