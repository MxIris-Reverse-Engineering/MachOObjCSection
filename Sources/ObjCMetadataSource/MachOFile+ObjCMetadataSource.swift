import Foundation
import MachOKit
import MachOKitExtensions
import MachOObjCSection
import ObjCDump

extension MachOFile: ObjCMetadataSource {
    public typealias ResolvedSource = MachOFile

    public func objcClassInfo<Class: ObjCClassProtocol>(
        of objcClass: Class,
        options: ObjCInfoOptions = .recursive
    ) -> ObjCClassInfo? {
        objcClass.info(in: self, options: options)
    }

    public func objcClassName<Class: ObjCClassProtocol>(of objcClass: Class) -> String? {
        objcClass.name(in: self)
    }

    /// The superclass of `objcClass`, paired with the file it was found in.
    ///
    /// In file mode this only crosses binaries **within one dyld shared
    /// cache**: `superClass(in: MachOFile)` follows a rebase to another image
    /// in the same cache, but has nothing to follow for a standalone binary
    /// whose superclass is bound from a dependency it never opened. The chain
    /// simply stops there. Image mode has no such limit — every dependency is
    /// already mapped into the process — so a superclass chain read from a
    /// standalone file can be shorter than the one read from the same binary
    /// loaded. Anything derived from the chain inherits that, most visibly
    /// `ObjCGenerationOptions.stripOverrides`, which then strips fewer members.
    public func objcSuperClass<Class: ObjCClassProtocol>(of objcClass: Class) -> (MachOFile, Class)? {
        // Explicitly typed: `superClass(in:)` also has a deprecated overload
        // returning a bare `Self?`, and the two are otherwise ambiguous here.
        let resolved: (MachOFile, Class)? = objcClass.superClass(in: self)
        return resolved
    }

    public func objcProtocolInfo<ObjCProtocol: ObjCProtocolProtocol>(
        of objcProtocol: ObjCProtocol,
        options: ObjCProtocolInfoOptions = .recursive
    ) -> ObjCProtocolInfo? {
        objcProtocol.info(in: self, options: options)
    }

    public func objcCategoryInfo<Category: ObjCCategoryProtocol>(
        of objcCategory: Category,
        options: ObjCInfoOptions = .recursive
    ) -> ObjCCategoryInfo? {
        objcCategory.info(in: self, options: options)
    }

    public func objcCategoryTargetClass<Category: ObjCCategoryProtocol>(
        of objcCategory: Category
    ) -> (MachOFile, Category.ObjCClass)? {
        // Explicitly typed for the same reason as `objcSuperClass(of:)`.
        let resolved: (MachOFile, Category.ObjCClass)? = objcCategory.class(in: self)
        return resolved
    }

    public func objcClassInfo(
        readOnlyDataOffset: Int,
        metaclassReadOnlyDataOffset: Int?,
        name: String,
        superClassName: String?,
        options: ObjCInfoOptions = .recursive
    ) -> (info: ObjCClassInfo, ivarNamesWithUnknownOffset: Set<String>)? {
        func classInfo<ReadOnlyData: ObjCClassRODataProtocol>(
            _: ReadOnlyData.Type
        ) -> (info: ObjCClassInfo, ivarNamesWithUnknownOffset: Set<String>)? {
            guard let readOnlyData = ReadOnlyData(offset: readOnlyDataOffset, in: self) else { return nil }
            let metaclassReadOnlyData = metaclassReadOnlyDataOffset.flatMap { ReadOnlyData(offset: $0, in: self) }
            return readOnlyData.classInfo(
                name: name,
                superClassName: superClassName,
                metaclassData: metaclassReadOnlyData,
                in: self,
                options: options
            )
        }
        return is64Bit ? classInfo(ObjCClassROData64.self) : classInfo(ObjCClassROData32.self)
    }

    public func objcCategoryInfo<Category: ObjCCategoryProtocol>(
        of objcCategory: Category,
        className: String,
        options: ObjCInfoOptions = .recursive
    ) -> ObjCCategoryInfo? {
        objcCategory.info(in: self, className: className, options: options)
    }

    /// The stub's offset in a dyld shared cache counts from the main cache's
    /// start, so a stub in another image of the cache keeps an offset no stub
    /// of this image has.
    public func objcCategoryTargetClassStubOffset<Category: ObjCCategoryProtocol>(
        of objcCategory: Category
    ) -> Int? {
        // Explicitly typed for the same reason as `objcSuperClass(of:)`.
        let resolved: (MachOFile, Category.ObjCStubClass)? = objcCategory.stubClass(in: self)
        return resolved?.1.offset
    }

    /// In file mode the raw `imp` is already an offset — `ObjCMethodList`
    /// converts it while decoding, resolving the slot's rebase to an offset
    /// from the main cache's start for a cache image and to the file offset
    /// for a standalone binary (see `ObjCMethodList.pointerMethod(_:in:entryOffset:)`).
    /// Relative method lists, which is what current arm64 binaries emit,
    /// produce an offset directly. So the value goes straight into
    /// `address(forOffset:)` with no base to subtract. A value past what an
    /// `Int` holds is no offset at all and is rejected rather than trapping.
    public func objcResolvedIMPAddress(forRawValue rawValue: UInt64) -> UInt64? {
        guard rawValue != 0, let offset = Int(exactly: rawValue) else { return nil }
        return address(forOffset: offset)
    }

    public func objcIvarOffsetVariableOffsets<Class: ObjCClassProtocol>(of objcClass: Class) -> [String: Int] {
        objcClass.ivarOffsetVariableOffsets(in: self)
    }

    /// An image's header sits at its `__TEXT` address. In a dyld shared cache
    /// an entry is that address plus its offset, counted from the shared
    /// region's start. In a standalone binary the address goes through the
    /// segment that maps it to a file offset, as a resolved pointer does.
    public func objcOffsets(ofExportedSymbolOffsets exportedSymbolOffsets: [Int]) -> [Int?] {
        let loadCommands = loadCommands
        guard let headerAddress = loadCommands.text64?.unsignedVirtualMemoryAddress
                ?? loadCommands.text?.unsignedVirtualMemoryAddress
        else {
            return exportedSymbolOffsets.map { _ in nil }
        }
        func address(ofExportedSymbolOffset exportedSymbolOffset: Int) -> UInt64? {
            guard exportedSymbolOffset >= 0 else { return nil }
            let (address, overflow) = headerAddress.addingReportingOverflow(UInt64(exportedSymbolOffset))
            return overflow ? nil : address
        }
        if let cache {
            let sharedRegionStart = cache.mainCacheHeader.sharedRegionStart
            return exportedSymbolOffsets.map { exportedSymbolOffset in
                guard let address = address(ofExportedSymbolOffset: exportedSymbolOffset),
                      address >= sharedRegionStart
                else { return nil }
                return Int(exactly: address - sharedRegionStart)
            }
        }
        return exportedSymbolOffsets.map { exportedSymbolOffset in
            address(ofExportedSymbolOffset: exportedSymbolOffset)
                .flatMap { fileOffset(of: $0) }
                .flatMap { Int(exactly: $0) }
        }
    }
}
