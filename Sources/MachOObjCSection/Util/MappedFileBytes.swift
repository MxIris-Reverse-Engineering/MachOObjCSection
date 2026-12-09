//
//  MappedFileBytes.swift
//  MachOObjCSection
//

import Foundation
@_spi(Support) import MachOKit

/// Bytes of a file MachOKit mapped when it opened the file — a Mach-O file, a
/// fat file, a dyld cache file — read in place.
///
/// This module once mapped every file it read a second time, one descriptor
/// per file, and opened each of those mappings with `try!`: an image of a
/// macOS 27 dyld cache spreads over 80-odd files, and reading a framework and
/// the images it links under the default limit of 256 descriptors ran out of
/// them and stopped the process. Reading through MachOKit's own mapping
/// (`fileBytes`, SPI `Support`) opens nothing.
///
/// Offsets count from the start of the file, as they did through the mapping
/// this replaces: a slice of a fat file starts at `headerStartOffset`, an
/// image of a dyld cache at `headerStartOffsetInCache`. Every read answers
/// with nothing — an empty sequence, `nil` — where the bytes asked for lie
/// outside the file. The offsets come out of the binary being read, and a
/// damaged one (a list count, a section size, a segment that claims more than
/// the file holds) must read as less than an intact one, not stop the process.
struct MappedFileBytes {
    let bytes: UnsafeRawBufferPointer

    /// The reader whose file handle owns the mapping, kept so that the bytes
    /// outlive a reader a lookup built for the occasion — a sub-cache, a main
    /// cache opened from one of its sub-cache files.
    private let owner: AnyObject

    private init(bytes: UnsafeRawBufferPointer, owner: AnyObject) {
        self.bytes = bytes
        self.owner = owner
    }

    init(of machO: MachOFile) {
        self.init(bytes: machO.fileBytes, owner: machO)
    }

    init(of cache: DyldCache) {
        self.init(bytes: cache.fileBytes, owner: cache)
    }

    var size: Int { bytes.count }

    @inline(__always)
    private func contains(offset: UInt64, length: Int) -> Bool {
        length >= 0
            && offset <= UInt64(bytes.count)
            && UInt64(length) <= UInt64(bytes.count) - offset
    }

    /// The `length` bytes at `offset` as bytes of their own, or `nil` when
    /// the file does not hold all of them.
    func slice(offset: UInt64, length: Int) -> MappedFileBytes? {
        guard contains(offset: offset, length: length) else { return nil }
        return MappedFileBytes(
            bytes: UnsafeRawBufferPointer(rebasing: bytes[Int(offset) ..< Int(offset) + length]),
            owner: owner
        )
    }
}

// MARK: - Data

extension MappedFileBytes {
    /// The `length` bytes at `offset`, or `nil` when the file does not hold
    /// all of them. A length that overflows — an entry count read out of a
    /// damaged list — is never held.
    func readDataInFile(offset: UInt64, length: Int) -> Data? {
        guard contains(offset: offset, length: length) else { return nil }
        return Data(UnsafeRawBufferPointer(rebasing: bytes[Int(offset) ..< Int(offset) + length]))
    }

    /// At most `count` bytes at `offset`, fewer where the file ends first;
    /// `nil` when `offset` lies past the end of the file.
    func readData(offset: UInt64, upToCount count: Int) -> Data? {
        guard count >= 0, offset <= UInt64(bytes.count) else { return nil }
        return readDataInFile(offset: offset, length: min(count, bytes.count - Int(offset)))
    }
}

// MARK: - Values

extension MappedFileBytes {
    @inline(__always)
    func read<Element>(
        offset: UInt64
    ) -> Optional<Element> where Element: LayoutWrapper {
        precondition(
            Element.layoutSize == MemoryLayout<Element>.size,
            "Invalid Layout Size"
        )
        guard contains(offset: offset, length: MemoryLayout<Element>.size) else { return nil }
        return bytes.loadUnaligned(fromByteOffset: Int(offset), as: Element.self)
    }

    @inline(__always)
    func read<Element>(
        offset: UInt64
    ) -> Optional<Element> {
        guard contains(offset: offset, length: MemoryLayout<Element>.size) else { return nil }
        return bytes.loadUnaligned(fromByteOffset: Int(offset), as: Element.self)
    }

    func read<Element>(
        offset: UInt64,
        swapHandler: ((inout Data) -> Void)?
    ) -> Optional<Element> where Element: LayoutWrapper {
        precondition(
            Element.layoutSize == MemoryLayout<Element>.size,
            "Invalid Layout Size"
        )
        guard var data = readDataInFile(offset: offset, length: Element.layoutSize) else {
            return nil
        }
        if let swapHandler { swapHandler(&data) }
        return data.withUnsafeBytes {
            $0.loadUnaligned(as: Element.self)
        }
    }

    func read<Element>(
        offset: UInt64,
        swapHandler: ((inout Data) -> Void)?
    ) -> Optional<Element> {
        guard var data = readDataInFile(offset: offset, length: MemoryLayout<Element>.size) else {
            return nil
        }
        if let swapHandler { swapHandler(&data) }
        return data.withUnsafeBytes {
            $0.loadUnaligned(as: Element.self)
        }
    }
}

// MARK: - Sequences

extension MappedFileBytes {
    func readDataSequence<Element>(
        offset: UInt64,
        numberOfElements: Int,
        swapHandler: ((inout Data) -> Void)? = nil
    ) -> DataSequence<Element> where Element: LayoutWrapper {
        precondition(
            Element.layoutSize == MemoryLayout<Element>.size,
            "Invalid Layout Size"
        )
        let (size, overflow) = Element.layoutSize.multipliedReportingOverflow(by: numberOfElements)
        guard !overflow, var data = readDataInFile(offset: offset, length: size) else {
            return .init(data: Data(), numberOfElements: 0)
        }
        if let swapHandler { swapHandler(&data) }
        return .init(
            data: data,
            numberOfElements: numberOfElements
        )
    }

    @_disfavoredOverload
    func readDataSequence<Element>(
        offset: UInt64,
        numberOfElements: Int,
        swapHandler: ((inout Data) -> Void)? = nil
    ) -> DataSequence<Element> {
        let (size, overflow) = MemoryLayout<Element>.size.multipliedReportingOverflow(by: numberOfElements)
        guard !overflow, var data = readDataInFile(offset: offset, length: size) else {
            return .init(data: Data(), numberOfElements: 0)
        }
        if let swapHandler { swapHandler(&data) }
        return .init(
            data: data,
            numberOfElements: numberOfElements
        )
    }

    func readDataSequence<Element>(
        offset: UInt64,
        entrySize: Int,
        numberOfElements: Int,
        swapHandler: ((inout Data) -> Void)? = nil
    ) -> DataSequence<Element> where Element: LayoutWrapper {
        precondition(
            Element.layoutSize == MemoryLayout<Element>.size,
            "Invalid Layout Size"
        )
        let (size, overflow) = entrySize.multipliedReportingOverflow(by: numberOfElements)
        guard !overflow, var data = readDataInFile(offset: offset, length: size) else {
            return .init(data: Data(), entrySize: entrySize)
        }
        if let swapHandler { swapHandler(&data) }
        return .init(
            data: data,
            entrySize: entrySize
        )
    }

    @_disfavoredOverload
    func readDataSequence<Element>(
        offset: UInt64,
        entrySize: Int,
        numberOfElements: Int,
        swapHandler: ((inout Data) -> Void)? = nil
    ) -> DataSequence<Element> {
        let (size, overflow) = entrySize.multipliedReportingOverflow(by: numberOfElements)
        guard !overflow, var data = readDataInFile(offset: offset, length: size) else {
            return .init(data: Data(), entrySize: entrySize)
        }
        if let swapHandler { swapHandler(&data) }
        return .init(
            data: data,
            entrySize: entrySize
        )
    }
}

// MARK: - Strings

extension MappedFileBytes {
    /// The C string at `offset`, or `nil` when `offset` lies outside the
    /// file or no terminator follows it before the file ends: what lies past
    /// the end is no part of the file, and may not be mapped at all.
    func readString(
        offset: UInt64
    ) -> String? {
        guard offset < UInt64(bytes.count), let baseAddress = bytes.baseAddress else { return nil }
        let start = baseAddress.advanced(by: Int(offset))
        let remainingSize = bytes.count - Int(offset)
        guard let terminator = memchr(start, 0, remainingSize) else { return nil }
        let length = UnsafeRawPointer(terminator) - start
        return String(decoding: UnsafeRawBufferPointer(start: start, count: length), as: UTF8.self)
    }

    /// The C string at `offset`; `size` is not consulted: the string ends at
    /// its terminator, as it does for the runtime.
    func readString(
        offset: UInt64,
        size: Int
    ) -> String? {
        readString(offset: offset)
    }
}
