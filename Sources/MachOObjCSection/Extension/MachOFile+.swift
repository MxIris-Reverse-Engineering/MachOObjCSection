//
//  MachOFile+.swift
//
//
//  Created by p-x9 on 2024/07/19
//
//

import Foundation
@_spi(Support) import MachOKit
internal import MachOKitExtensions

// MARK: - dyld cache
//
// `cache(for:)`, `cacheAndFileOffset(for:)` and `cacheAndFileOffset(fromStart:)`
// come from MachOKitExtensions, which builds each sub-cache of the file's cache
// once and hands back the same instance every time. The copies this module
// kept assembled a sub-cache afresh for every read that crossed into one, and
// from a cache opened from its main file alone that meant opening and mapping
// the file again.

// MARK: - file bytes
//
// Every read goes through the mapping MachOKit made when it opened the file
// (`MappedFileBytes`), never through one of this module's own.
extension MachOFile {
    func fileBytesAndOffset(
        forAddress address: UInt64
    ) -> (MappedFileBytes, UInt64)? {
        if !isLoadedFromDyldCache,
           let fileOffset = representableFileOffset(of: address) {
            return (MappedFileBytes(of: self), fileOffset + numericCast(headerStartOffset))
        }

        // Looked up as the address it is: one below the shared region — a slot
        // still in its slide info encoding, say — lies in no mapping and
        // resolves to nil, where subtracting the region start would trap.
        if let (_cache, fileOffset) = cacheAndFileOffset(for: address) {
            return (MappedFileBytes(of: _cache), fileOffset)
        }

        return nil
    }

    /// `fileOffset(of:)`, or `nil` where a damaged segment leads past the
    /// largest `Int`, which offsets are converted to all over: no file reaches
    /// that far. An offset past the end of this file is still answered; reading
    /// there is what comes up empty.
    func representableFileOffset(of address: UInt64) -> UInt64? {
        guard let offset = fileOffset(of: address),
              offset <= UInt64(Int.max - headerStartOffset) else {
            return nil
        }
        return offset
    }

    func fileBytesAndOffset(
        forOffset offset: UInt64
    ) -> (MappedFileBytes, UInt64)? {
        if !isLoadedFromDyldCache {
            return (MappedFileBytes(of: self), offset + numericCast(headerStartOffset))
        }

        if let (_cache, fileOffset) = cacheAndFileOffset(
            fromStart: offset
           ) {
            return (MappedFileBytes(of: _cache), fileOffset)
        }

        return nil
    }

    func fileBytesAndOffset(
        forResolvedValue resolved: ResolvedValue
    ) -> (MappedFileBytes, UInt64)? {
        // ResolvedValue.offset follows fileBytesAndOffset(forOffset:)'s convention:
        // Mach-O file offset for ordinary files, main-cache-start offset for dyld cache images.
        fileBytesAndOffset(forOffset: resolved.offset)
    }

    /// Whether `address` lies in memory the file keeps no bytes of (`__bss`),
    /// which holds zeros when the image is loaded. `fileOffset(of:)` answers for
    /// such an address too, with a place in whatever segment comes next.
    ///
    /// Never so in a dyld cache, whose files hold those zeros.
    func isZeroFilled(atAddress address: UInt64) -> Bool {
        guard !isLoadedFromDyldCache else { return false }
        let address = stripPointerTags(of: address)
        return segments.contains { segment in
            let startAddress = segment.unsignedVirtualMemoryAddress
            guard address >= startAddress else { return false }
            let distance = address - startAddress
            return distance < segment.unsignedVirtualMemorySize && distance >= segment.unsignedFileSize
        }
    }

    /// Where the list `entry` leads to is; `nil` outside a dyld cache, and
    /// where a damaged entry leads before the cache's start.
    func relativeListLocation(
        for entry: RelativeListListEntry
    ) -> (image: MachOFile, cache: DyldCache, fileOffset: UInt64)? {
        guard let offset = UInt64(exactly: entry.offset + entry.listOffset),
              let cache,
              let located = cache._machO(at: entry.imageIndex) else {
            return nil
        }

        // Looked up in every file of the cache, not just the one holding the
        // image's header: since macOS 26.4 a cache keeps each group of images'
        // data in files of its own (`.dylddata`), so a property or protocol
        // list lies in another file than its image's header.
        guard let (listCache, fileOffset) = located.value.cacheAndFileOffset(fromStart: offset) else {
            return nil
        }

        return (located.value, listCache, fileOffset)
    }
}

// MARK: - rebase / bind
//
// Bind lookups come from MachOKitExtensions (`resolveBind(fileOffset:)`,
// `isBind(fileOffset:)`, `resolveSelfBind(fileOffset:)`), which read the
// LC_DYLD_INFO(_ONLY) opcode streams of a file that predates chained fixups as
// well as the chained fixups themselves.
extension MachOFile {
    /// The name of the symbol the bind at `fileOffset` names.
    func boundSymbolName(atFileOffset fileOffset: Int) -> String? {
        resolveBind(fileOffset: fileOffset)
    }

    /// Whether the slot at `fileOffset` holds a bind.
    func holdsBind(atFileOffset fileOffset: Int) -> Bool {
        isBind(fileOffset: fileOffset)
    }

    /// Resolves a rebase from an `UnresolvedValue`.
    ///
    /// If the Mach-O is backed by dyld shared cache(s):
    /// - find which cache actually contains this offset
    /// - ask that cache to resolve the rebase at its local file offset
    /// - return the resolved address together with the “offset from the main cache start”
    ///
    /// Otherwise (non-cache Mach-O):
    /// - resolve against the file directly
    /// - a bind to this image's own export (`BIND_SPECIAL_DYLIB_SELF`, what
    ///   `-interposable` links every pointer to an exported symbol as)
    ///   resolves to that export, as dyld resolves it at load time
    /// - a bind into another image resolves to nothing: its slot holds the
    ///   bind's encoding, not an address in this image
    ///
    /// If it cannot be resolved, we still return a `ResolvedValue` that contains:
    /// - the raw input value (unrebased), unless it is null
    /// - file offset resolved from that raw value
    ///
    /// - Parameter unresolvedValue: position (file offset) and raw pointer value stored in the image
    /// - Returns: resolved value and offset
    func resolveRebase(
        _ unresolvedValue: UnresolvedValue
    ) -> ResolvedValue? {
        let offset: UInt64 = numericCast(unresolvedValue.fieldOffset)

        if let (cache, _offset) = cacheAndFileOffset(
            fromStart: offset
        ) {
            let address = cache.resolveOptionalRebase(at: _offset) ?? unresolvedValue.value
            // The raw value stands in when the slot has no rebase to resolve,
            // and a raw slot can be null or an encoding the slide info decoder
            // did not take: neither is an address in the shared region.
            guard address >= cache.mainCacheHeader.sharedRegionStart else {
                return nil
            }
            return .init(
                address: address,
                offset: address - cache.mainCacheHeader.sharedRegionStart
            )
        }

        // Both answer how far the target lies from the image's start. That is no
        // place in the file once zero-filled memory lies in between, and in an
        // executable, whose unmapped first segment covers every such distance,
        // `fileOffset(of:)` answers it back unchanged.
        if let targetDistance = cached.resolveOptionalRebase(at: offset) ?? resolveSelfBind(fileOffset: Int(offset)) {
            // A fileset's fixups count from the outer file's start.
            let address = targetDistance &+ ((fileset ?? self).preferredLoadAddress ?? 0)
            guard let resolvedFileOffset = representableFileOffset(of: address) else {
                return nil
            }
            return .init(
                address: address,
                offset: resolvedFileOffset
            )
        }

        // Covers the LC_DYLD_INFO(_ONLY) opcode streams as well as chained
        // fixups. A bind slot there holds the bind's addend — usually zero —
        // which the fallback below would take for the address of the Mach-O
        // header.
        if resolveBind(fileOffset: Int(offset)) != nil {
            return nil
        }

        guard unresolvedValue.value != 0,
              let fallbackFileOffset = representableFileOffset(of: unresolvedValue.value) else {
            return nil
        }
        return .init(
            address: unresolvedValue.value,
            offset: fallbackFileOffset
        )
    }
}

// MARK: - Objective-C
extension MachOFile {
    /// What a method name in a relative method list of the image's dyld cache
    /// counts from; `nil` for an image outside a cache, whose lists never name
    /// selectors directly, and for a cache whose Objective-C optimization data
    /// cannot be read.
    var relativeMethodNameBase: RelativeMethodNameBase? {
        if let cache {
            if let fullCache = cache._cachedFullCache {
                return fullCache.relativeMethodNameBase
            }
            return cache.locateValueSkippingUnreadableSubCaches(\.relativeMethodNameBase)?.value
        }

        return nil
    }

    func findObjCSection64(for section: ObjCMachOSection) -> Section64? {
        findObjCSection64(for: section.rawValue)
    }

    func findObjCSection32(for section: ObjCMachOSection) -> Section? {
        findObjCSection32(for: section.rawValue)
    }

    // [dyld implementation](https://github.com/apple-oss-distributions/dyld/blob/66c652a1f1f6b7b5266b8bbfd51cb0965d67cc44/common/MachOFile.cpp#L3880)
    func findObjCSection64(for name: String) -> Section64? {
        let segmentNames = [
            "__DATA", "__DATA_CONST", "__DATA_DIRTY"
        ]
        let segments = segments64
        for segment in segments {
            guard segmentNames.contains(segment.segmentName) else {
                continue
            }
            if let section = segment._section(for: name, in: self) {
                return section
            }
        }
        return nil
    }

    func findObjCSection32(for name: String) -> Section? {
        let segmentNames = [
            "__DATA", "__DATA_CONST", "__DATA_DIRTY"
        ]
        let segments = segments32
        for segment in segments {
            guard segmentNames.contains(segment.segmentName) else {
                continue
            }
            if let section = segment._section(for: name, in: self) {
                return section
            }
        }
        return nil
    }
}

extension MachOFile {
    var objcImageIndex: Int? {
        guard isLoadedFromDyldCache else { return nil }
        guard let cache else { return nil }
        if let located = cache._headerOptimizationRO64,
           let info = located.value.headerInfo(in: located.cache, for: self) {
            return info.index
        }
        if let located = cache._headerOptimizationRO32,
           let info = located.value.headerInfo(in: located.cache, for: self) {
            return info.index
        }
        return nil
    }
}
