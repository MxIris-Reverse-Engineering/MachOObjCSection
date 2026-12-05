//
//  _FileIOProtocol+.swift
//  MachOKit
//
//  Created by p-x9 on 2025/05/06
//
//

// Copied from https://github.com/p-x9/MachOKit/blob/e5c946ad1c9d5d07798d9885b2b66946b5db88c6/Sources/MachOKit/Extension/_FileIOProtocol%2B.swift

import Foundation
@_spi(Support) import MachOKit
#if compiler(>=6.0) || (compiler(>=5.10) && hasFeature(AccessLevelOnImport))
internal import FileIO
#else
@_implementationOnly import FileIO
#endif

// Every read here answers with nothing — an empty sequence, `nil` — where the
// bytes asked for lie outside the file. The offsets come out of the binary
// being read, and a damaged one (a list count, a section size, a segment that
// claims more than the file holds) must read as less than an intact one, not
// stop the process: one damaged file in a batch would end the run for every
// other.

extension _FileIOProtocol {
    func readDataSequence<Element>(
        offset: UInt64,
        numberOfElements: Int,
        swapHandler: ((inout Data) -> Void)? = nil
    ) -> DataSequence<Element> where Element: LayoutWrapper {
        precondition(
            Element.layoutSize == MemoryLayout<Element>.size,
            "Invalid Layout Size"
        )
        let size = Element.layoutSize * numberOfElements
        guard var data = readDataInFile(offset: offset, length: size) else {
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
        let size = MemoryLayout<Element>.size * numberOfElements
        guard var data = readDataInFile(offset: offset, length: size) else {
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
        let size = entrySize * numberOfElements
        guard var data = readDataInFile(offset: offset, length: size) else {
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
        let size = entrySize * numberOfElements
        guard var data = readDataInFile(offset: offset, length: size) else {
            return .init(data: Data(), entrySize: entrySize)
        }
        if let swapHandler { swapHandler(&data) }
        return .init(
            data: data,
            entrySize: entrySize
        )
    }

    /// The `length` bytes at `offset`, or `nil` when the file does not hold
    /// all of them. A length that overflows — an entry count read out of a
    /// damaged list — is never held.
    func readDataInFile(offset: UInt64, length: Int) -> Data? {
        guard length >= 0,
              let data = try? readData(offset: numericCast(offset), length: length),
              data.count == length else {
            return nil
        }
        return data
    }
}

extension _FileIOProtocol {
    @inline(__always)
    func read<Element>(
        offset: UInt64
    ) -> Optional<Element> where Element: LayoutWrapper {
        precondition(
            Element.layoutSize == MemoryLayout<Element>.size,
            "Invalid Layout Size"
        )
        return try? read(offset: numericCast(offset), as: Element.self)
    }

    @inline(__always)
    func read<Element>(
        offset: UInt64
    ) -> Optional<Element> {
        try? read(offset: numericCast(offset), as: Element.self)
    }
}

extension _FileIOProtocol {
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
            $0.load(as: Element.self)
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
            $0.load(as: Element.self)
        }
    }
}

extension _FileIOProtocol {
    @_disfavoredOverload
    @inline(__always)
    func readString(
        offset: UInt64,
        size: Int
    ) -> String? {
        guard let data = readDataInFile(offset: offset, length: size) else {
            return nil
        }
        return String(cString: data)
    }

    @_disfavoredOverload
    @inline(__always)
    func readString(
        offset: UInt64,
        step: Int = 10
    ) -> String? {
        var data = Data()
        var offset = offset
        while true {
            guard let new = try? readData(
                offset: numericCast(offset),
                upToCount: step
            ) else { break }
            if new.isEmpty { break }
            data.append(new)
            if new.contains(0) { break }
            offset += UInt64(new.count)
        }

        return String(cString: data)
    }
}

extension MemoryMappedFile {
    /// The C string at `offset`, or `nil` when `offset` lies outside the
    /// file or no terminator follows it before the file ends: what lies past
    /// the end is no part of the file, and may not be mapped at all.
    @inline(__always)
    func readString(
        offset: UInt64
    ) -> String? {
        guard offset < UInt64(size) else { return nil }
        let start = UnsafeRawPointer(ptr.advanced(by: Int(offset)))
        let remainingSize = size - Int(offset)
        guard let terminator = memchr(start, 0, remainingSize) else { return nil }
        let length = UnsafeRawPointer(terminator) - start
        return String(decoding: UnsafeRawBufferPointer(start: start, count: length), as: UTF8.self)
    }

    @inline(__always)
    func readString(
        offset: UInt64,
        size: Int // ignored
    ) -> String? {
        readString(offset: offset)
    }

    @inline(__always)
    func readString(
        offset: UInt64,
        step: Int = 10 // ignored
    ) -> String? {
        readString(offset: offset)
    }
}

extension _FileIOProtocol {
    @inline(__always)
    func readAllData() throws -> Data {
        try readData(offset: 0, length: size)
    }
}
