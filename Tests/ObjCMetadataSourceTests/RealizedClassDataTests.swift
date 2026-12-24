import Testing
import Foundation
import MachOKit
@_spi(Core) @testable import MachOObjCSection

/// A realized class is read through its `class_rw_t`, of which the runtime
/// allocates only what it needs: 16 bytes for a class on macOS 27, up to and
/// including `ro_or_rw_ext`, and 32 for a metaclass. What lies past them is
/// another allocation's, or under `libgmalloc` no memory at all.
@Suite("Runtime data of realized classes")
struct RealizedClassDataTests {
    /// How much of a class's `class_rw_t` is sure to be there.
    private static let allocatedSize = 16

    /// A class whose `class_rw_t` ends in `trailingBytes` that are not its
    /// own, and then in a page that cannot be read, handed to `body` with an
    /// image to read it in.
    private func withClassData(followedBy trailingBytes: [UInt8], _ body: (ObjCClass64, MachOImage) throws -> Void) throws {
        let pageSize = Int(getpagesize())
        let mapping = try #require(mmap(nil, 2 * pageSize, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0))
        try #require(mapping != MAP_FAILED)
        defer { munmap(mapping, 2 * pageSize) }
        try #require(mprotect(mapping + pageSize, pageSize, PROT_NONE) == 0)

        let readWriteData = mapping + pageSize - trailingBytes.count - Self.allocatedSize
        (readWriteData + Self.allocatedSize).copyMemory(from: trailingBytes, byteCount: trailingBytes.count)
        readWriteData.storeBytes(of: 0x8000_0000, as: UInt32.self) // RW_REALIZED
        readWriteData.storeBytes(of: 7, toByteOffset: 4, as: UInt16.self)
        readWriteData.storeBytes(of: 9, toByteOffset: 6, as: UInt16.self)
        readWriteData.storeBytes(of: 0x1234_5678, toByteOffset: 8, as: UInt64.self)

        let image = try #require(MachOImage(name: "Foundation"))
        let isReadWritePointer: UInt64 = 1 << 63 // FAST_IS_RW_POINTER_64
        let layout = ObjCClass64.Layout(
            isa: 0,
            superclass: 0,
            methodCacheBuckets: 0,
            methodCacheProperties: 0,
            dataVMAddrAndFastFlags: UInt64(UInt(bitPattern: readWriteData)) | isReadWritePointer,
            swiftClassFlags: 0
        )
        try body(ObjCClass64(layout: layout, offset: 0), image)
    }

    @Test("Data at the end of readable memory is read")
    func dataBeforeAnUnreadablePageIsRead() throws {
        try withClassData(followedBy: []) { objCClass, image in
            let readWriteData = try #require(objCClass.classRWData(in: image))
            #expect(readWriteData.layout.flags == 0x8000_0000)
            #expect(readWriteData.layout.witness == 7)
            #expect(readWriteData.index == 9)
            #expect(readWriteData.layout.ro_or_rw_ext == 0x1234_5678)
        }
    }

    /// The two fields past what is allocated say nothing, rather than what
    /// happens to lie there.
    @Test("What lies past the allocation is not read as a class's relatives")
    func theBytesPastTheAllocationAreNotRead() throws {
        try withClassData(followedBy: [UInt8](repeating: 0xAB, count: 16)) { objCClass, image in
            let readWriteData = try #require(objCClass.classRWData(in: image))
            #expect(readWriteData.layout.ro_or_rw_ext == 0x1234_5678)
            #expect(readWriteData.layout.firstSubclass == 0)
            #expect(readWriteData.layout.nextSiblingClass == 0)
        }
    }

    /// The runtime's own data. Run under `libgmalloc`, which puts a page that
    /// cannot be read after every allocation, this is the case above.
    @Test("A class the runtime realized reads its name and methods")
    func aRealizedClassReadsItsNameAndMethods() throws {
        let objCClass = try Self.realizedClass()
        let image = try #require(MachOImage(name: "Foundation"))
        #expect(objCClass.hasRWPointer(in: image))
        let readWriteData = try #require(objCClass.classRWData(in: image))
        #expect(readWriteData.flags.contains(.realized))
        let readOnlyData = try #require(readWriteData.classROData(in: image) ?? readWriteData.ext(in: image)?.classROData(in: image))
        #expect(readOnlyData.name(in: image) == "NSMutableAttributedString")
    }

    /// Foundation's `NSMutableAttributedString`, realized by being used.
    private static func realizedClass() throws -> ObjCClass64 {
        _ = NSMutableAttributedString(string: "")
        let image = try #require(MachOImage(name: "Foundation"))
        let pointer = UnsafeRawPointer(Unmanaged.passUnretained(NSMutableAttributedString.self as AnyObject).toOpaque())
        return ObjCClass64(
            layout: pointer.load(as: ObjCClass64.Layout.self),
            offset: Int(bitPattern: pointer) - Int(bitPattern: image.ptr)
        )
    }
}
