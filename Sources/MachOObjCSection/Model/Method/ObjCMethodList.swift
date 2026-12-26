//
//  ObjCMethodList.swift
//
//
//  Created by p-x9 on 2024/05/16
//
//

import Foundation
@_spi(Support) import MachOKit
import MachOReading

// https://github.com/apple-oss-distributions/objc4/blob/01edf1705fbc3ff78a423cd21e03dfc21eb4d780/runtime/objc-runtime-new.h#L707

// https://github.com/apple-oss-distributions/dyld/blob/25174f1accc4d352d9e7e6294835f9e6e9b3c7bf/common/ObjCVisitor.h#L191

public struct ObjCMethodList: EntrySizeListProtocol {
    public typealias Entry = ObjCMethod

    /// Position of this list.
    ///
    /// The origin depends on where the Mach-O comes from.
    /// - Mach-O file: file offset from the start of the Mach-O header.
    /// - Mach-O in a dyld cache file: offset in the address space from the start (header) of the main cache.
    /// - Loaded Mach-O (`MachOImage`): offset from the start of the Mach-O header.
    public let offset: Int
    public let header: Header
    public let is64Bit: Bool
}

extension ObjCMethodList {
    init(
        ptr: UnsafeRawPointer,
        offset: Int,
        is64Bit: Bool
    ) {
        self.offset = offset
        self.header = ptr.assumingMemoryBound(to: Header.self).pointee
        self.is64Bit = is64Bit
    }
}

extension ObjCMethodList {
    public var isListOfLists: Bool {
        offset & 1 == 1
    }
}

extension ObjCMethodList {
    public static var flagMask: UInt32 { 0xffff0003 }
}

extension ObjCMethodList {
    typealias Mask = ObjCMethodListMask

    public var listKind: ObjCMethod.Kind {
        if usesRelativeOffsets {
            if usesOffsetsFromTypeBuffer {
                return .relativeDirectSelectorsAndTypes
            } else if usesOffsetsFromSelectorBuffer {
                return .relativeDirectSelectors
            }
            return .relativeIndirect
        }
        return .pointer
    }

    public var usesOffsetsFromTypeBuffer: Bool {
        header.entsizeAndFlags & Mask.usesTypeOffsets != 0
    }

    public var usesOffsetsFromSelectorBuffer: Bool {
        header.entsizeAndFlags & Mask.usesSelectorOffsets != 0
    }

    public var usesRelativeOffsets: Bool {
        header.entsizeAndFlags & Mask.isRelative != 0
    }
}

extension ObjCMethodList {
    func isValidEntrySize(is64Bit: Bool) -> Bool {
        switch listKind {
        case .pointer where is64Bit:
            MemoryLayout<ObjCMethod.Pointer64>.size == entrySize
        case .pointer:
            MemoryLayout<ObjCMethod.Pointer32>.size == entrySize
        case .relativeDirectSelectors:
            MemoryLayout<ObjCMethod.RelativeDirect>.size == entrySize
        case .relativeDirectSelectorsAndTypes:
            MemoryLayout<ObjCMethod.RelativeDirect>.size == entrySize
        case .relativeIndirect:
            MemoryLayout<ObjCMethod.RelativeInDirect>.size == entrySize
        }
    }
}

extension ObjCMethodList {
    public func methods(
        in machO: MachOImage
    ) -> [ObjCMethod] {
        guard !isListOfLists else {
            assertionFailure()
            return []
        }

        let ptr = machO.ptr.advanced(by: offset)
        let start = ptr.advanced(by: MemoryLayout<Header>.size)

        switch listKind {
        case .pointer:
            let sequence = MemorySequence(
                basePointer: start.assumingMemoryBound(
                    to: ObjCMethod.Pointer.self
                ),
                numberOfElements: count
            )
            let size = MemoryLayout<ObjCMethod.Pointer>.size
            return sequence
                .enumerated()
                .map {
                    ObjCMethod(
                        $1,
                        offset: entryOffset(at: $0, entrySize: size)
                    )
                }

        case .relativeDirectSelectors:
            let sequence = MemorySequence(
                basePointer: start.assumingMemoryBound(
                    to: ObjCMethod.RelativeDirect.self
                ),
                numberOfElements: count
            )
            let size = MemoryLayout<ObjCMethod.RelativeDirect>.size
            return sequence
                .enumerated()
                .map {
                    ObjCMethod(
                        $1,
                        at: start.advanced(by: size * $0),
                        offset: entryOffset(at: $0, entrySize: size),
                        isRelativeDirectType: false
                    )
                }

        case .relativeDirectSelectorsAndTypes:
            let sequence = MemorySequence(
                basePointer: start.assumingMemoryBound(
                    to: ObjCMethod.RelativeDirect.self
                ),
                numberOfElements: count
            )
            let size = MemoryLayout<ObjCMethod.RelativeDirect>.size
            return sequence
                .enumerated()
                .map {
                    ObjCMethod(
                        $1,
                        at: start.advanced(by: size * $0),
                        offset: entryOffset(at: $0, entrySize: size),
                        isRelativeDirectType: true
                    )
                }

        case .relativeIndirect:
            let sequence = MemorySequence(
                basePointer: start.assumingMemoryBound(
                    to: ObjCMethod.RelativeInDirect.self
                ),
                numberOfElements: count
            )
            let size = MemoryLayout<ObjCMethod.RelativeInDirect>.size
            return sequence
                .enumerated()
                .map {
                    ObjCMethod(
                        $1,
                        at: start.advanced(by: size * $0),
                        offset: entryOffset(at: $0, entrySize: size)
                    )
                }
        }
    }

    public func methods(
        in machO: MachOFile
    ) -> [ObjCMethod]? {
        guard !isListOfLists else {
            assertionFailure()
            return nil
        }

        let offset: UInt64 = numericCast(offset + MemoryLayout<Header>.size)
        guard let (fileBytes, fileOffset) = machO.fileBytesAndOffset(forOffset: offset) else {
            return nil
        }

        switch listKind {
        case .pointer where machO.is64Bit:
            let sequence: DataSequence<ObjCMethod.Pointer64> = fileBytes.readDataSequence(
                offset: fileOffset,
                numberOfElements: count,
                swapHandler: nil
            )
            let size = MemoryLayout<ObjCMethod.Pointer64>.size
            return sequence.enumerated()
                .map {
                    pointerMethod(
                        $1,
                        in: machO,
                        entryOffset: numericCast(offset) + $0 * size
                    )
                }
        case .pointer:
            let sequence: DataSequence<ObjCMethod.Pointer32> = fileBytes.readDataSequence(
                offset: fileOffset,
                numberOfElements: count,
                swapHandler: nil
            )
            let size = MemoryLayout<ObjCMethod.Pointer32>.size
            return sequence.enumerated()
                .map {
                    pointerMethod(
                        $1,
                        in: machO,
                        entryOffset: numericCast(offset) + $0 * size
                    )
                }

        case .relativeIndirect:
            let sequence: DataSequence<ObjCMethod.RelativeInDirect> = fileBytes.readDataSequence(
                offset: fileOffset,
                numberOfElements: count,
                swapHandler: nil
            )
            let size = MemoryLayout<ObjCMethod.RelativeInDirect>.size
            return sequence.enumerated()
                .map {
                    let offset = numericCast(offset) + $0 * size
                    let fileOffset = numericCast(fileOffset) + $0 * size
                    return indirectMethod(
                        $1,
                        in: machO,
                        fileBytes: fileBytes,
                        entryOffset: numericCast(offset),
                        fileOffset: numericCast(fileOffset)
                    )
                }

        case .relativeDirectSelectors:
            let sequence: DataSequence<ObjCMethod.RelativeDirect> = fileBytes.readDataSequence(
                offset: fileOffset,
                numberOfElements: count,
                swapHandler: nil
            )

            let size = MemoryLayout<ObjCMethod.RelativeDirect>.size
            let nameBase = machO.relativeMethodNameBase
            return sequence.enumerated()
                .map {
                    let offset = numericCast(offset) + $0 * size
                    return directMethod(
                        $1,
                        in: machO,
                        entryOffset: numericCast(offset),
                        nameBaseOffset: nameBase?.offset(forNameFieldAt: numericCast(offset)),
                        typesFromNameBase: false
                    )
                }

        case .relativeDirectSelectorsAndTypes:
            let sequence: DataSequence<ObjCMethod.RelativeDirect> = fileBytes.readDataSequence(
                offset: fileOffset,
                numberOfElements: count,
                swapHandler: nil
            )

            let size = MemoryLayout<ObjCMethod.RelativeDirect>.size
            let nameBase = machO.relativeMethodNameBase
            return sequence.enumerated()
                .map {
                    let offset = numericCast(offset) + $0 * size
                    return directMethod(
                        $1,
                        in: machO,
                        entryOffset: numericCast(offset),
                        nameBaseOffset: nameBase?.offset(forNameFieldAt: numericCast(offset)),
                        typesFromNameBase: true // NOTE: offset from selector
                    )
                }
        }
    }
}

extension ObjCMethodList {
    // Every field of a pointer-format entry is a pointer slot. In a dyld cache
    // a slot holds its mapping's slide info encoding, not an address — under
    // slide info v5 an offset from the cache start, which is below the shared
    // region — so each one is resolved through its rebase before it is read.
    private func pointerMethod(
        _ pointer: ObjCMethod.Pointer64,
        in machO: MachOFile,
        entryOffset: Int
    ) -> ObjCMethod {
        ObjCMethod(
            name: resolveString(
                in: machO,
                slot: .init(fieldOffset: entryOffset, value: pointer.name)
            ),
            types: resolveString(
                in: machO,
                slot: .init(fieldOffset: entryOffset + 8, value: pointer.types)
            ),
            imp: resolveOffset(
                in: machO,
                slot: .init(fieldOffset: entryOffset + 16, value: pointer.imp)
            ),
            offset: entryOffset
        )
    }

    private func pointerMethod(
        _ pointer: ObjCMethod.Pointer32,
        in machO: MachOFile,
        entryOffset: Int
    ) -> ObjCMethod {
        ObjCMethod(
            name: resolveString(
                in: machO,
                slot: .init(fieldOffset: entryOffset, value: numericCast(pointer.name))
            ),
            types: resolveString(
                in: machO,
                slot: .init(fieldOffset: entryOffset + 4, value: numericCast(pointer.types))
            ),
            imp: resolveOffset(
                in: machO,
                slot: .init(fieldOffset: entryOffset + 8, value: numericCast(pointer.imp))
            ),
            offset: entryOffset
        )
    }

    private func indirectMethod(
        _ relativeIndirect: ObjCMethod.RelativeInDirect,
        in machO: MachOFile,
        fileBytes: MappedFileBytes,
        entryOffset: UInt64,
        fileOffset: UInt64
    ) -> ObjCMethod {
        // The name is an offset to a selector reference: a pointer-sized slot
        // that holds the selector's address in its rebase encoding, a chained
        // fixup on disk. Like any pointer slot it is read at pointer width and
        // decoded through its rebase; taken raw, the fixup's distance to the
        // next one stays in the value, and in a 32-bit image the tag mask does
        // not clear it, so no name resolved.
        let selectorReferenceOffset = resolvedOffset(
            in: machO,
            base: entryOffset,
            relative: relativeIndirect.name.offset
        ) ?? 0
        // Where the slot lies in the file the entries are read from: as far from
        // the entry as in the image's own offsets.
        let selectorReferenceFileOffset = fileOffset &+ (selectorReferenceOffset &- entryOffset)
        let selectorReference: UInt64 = if machO.is64Bit {
            (fileBytes.read(offset: selectorReferenceFileOffset) as UInt64?) ?? 0
        } else {
            numericCast((fileBytes.read(offset: selectorReferenceFileOffset) as UInt32?) ?? 0)
        }
        let types = resolvedOffset(
            in: machO,
            base: entryOffset,
            relative: relativeIndirect.types.offset,
            adjustment: 4
        ).map { fileOffset &+ ($0 &- entryOffset) } ?? 0

        let imp: UInt64 = if relativeIndirect.imp.isNull {
            0
        } else {
            resolvedOffset(
                in: machO,
                base: entryOffset,
                relative: relativeIndirect.imp.offset,
                adjustment: 8
            ) ?? 0
        }

        return ObjCMethod(
            name: resolveString(
                in: machO,
                slot: .init(
                    fieldOffset: numericCast(selectorReferenceOffset),
                    value: selectorReference
                )
            ),
            types: fileBytes.readString(
                offset: numericCast(types)
            ) ?? "",
            imp: imp,
            offset: numericCast(entryOffset)
        )
    }

    /// - Parameters:
    ///   - nameBaseOffset: What the name counts from, as the cache's
    ///     `RelativeMethodNameBase` places it. `nil` when the cache does not
    ///     say, which leaves the name empty rather than read from a guess: the
    ///     cache start, taken for one before, turned every macOS 11 name into
    ///     whatever bytes it landed on.
    ///   - typesFromNameBase: Whether the types count from the same base as
    ///     the name rather than from their own field.
    private func directMethod(
        _ relativeDirect: ObjCMethod.RelativeDirect,
        in machO: MachOFile,
        entryOffset: UInt64,
        nameBaseOffset: UInt64?,
        typesFromNameBase: Bool
    ) -> ObjCMethod {
        let nameOffset = nameBaseOffset.flatMap {
            resolvedOffset(
                in: machO,
                base: $0,
                relative: relativeDirect.name.offset
            )
        }

        let typesOffset: UInt64?
        if typesFromNameBase {
            typesOffset = nameBaseOffset.flatMap {
                resolvedOffset(
                    in: machO,
                    base: $0,
                    relative: relativeDirect.types.offset
                )
            }
        } else {
            typesOffset = resolvedOffset(
                in: machO,
                base: entryOffset,
                relative: relativeDirect.types.offset,
                adjustment: 4
            )
        }

        let imp: UInt64 = if relativeDirect.imp.isNull {
            0
        } else {
            resolvedOffset(
                in: machO,
                base: entryOffset,
                relative: relativeDirect.imp.offset,
                adjustment: 8
            ) ?? 0
        }

        return ObjCMethod(
            name: nameOffset.map {
                resolveString(in: machO, forOffset: $0)
            } ?? "",
            types: typesOffset.map {
                resolveString(in: machO, forOffset: $0)
            } ?? "",
            imp: imp,
            offset: numericCast(entryOffset)
        )
    }
}

extension ObjCMethodList {
    private func entryOffset(at index: Int, entrySize: Int) -> Int {
        offset + MemoryLayout<Header>.size + entrySize * index
    }

    /// Where a relative field `adjustment` bytes past `base` leads.
    ///
    /// The number counts in memory. In a standalone file whose list lies behind
    /// zero-filled memory, which takes addresses and no bytes of the file, the
    /// distance in the file is another; only the reader knows it.
    private func resolvedOffset<Offset: BinaryInteger>(
        in machO: MachOFile,
        base: UInt64,
        relative: Offset,
        adjustment: UInt64 = 0
    ) -> UInt64? {
        guard let base = Int(exactly: base),
              let relative = Int(exactly: relative),
              let adjustment = Int(exactly: adjustment) else {
            return nil
        }
        let resolved = MachOContext(machO).advanceAddress(base + adjustment, by: relative)
        guard resolved >= 0 else {
            return nil
        }
        return UInt64(resolved)
    }

    private func resolveString(
        in machO: MachOFile,
        forOffset offset: UInt64
    ) -> String {
        guard let (fileBytes, fileOffset) = machO.fileBytesAndOffset(forOffset: offset) else {
            return ""
        }
        return fileBytes.readString(offset: fileOffset) ?? ""
    }

    /// The string a pointer slot points to, the slot resolved through its
    /// rebase first.
    private func resolveString(
        in machO: MachOFile,
        slot: UnresolvedValue
    ) -> String {
        guard slot.value != 0,
              let resolved = machO.resolveRebase(slot),
              let (fileBytes, fileOffset) = machO.fileBytesAndOffset(forResolvedValue: resolved) else {
            return ""
        }
        return fileBytes.readString(offset: fileOffset) ?? ""
    }

    /// The offset a pointer slot points to, the slot resolved through its
    /// rebase first: from the main cache's start for a dyld cache image, from
    /// the Mach-O header for a file. A null slot — every protocol method's
    /// `imp` — stays 0.
    private func resolveOffset(
        in machO: MachOFile,
        slot: UnresolvedValue
    ) -> UInt64 {
        guard slot.value != 0,
              let resolved = machO.resolveRebase(slot) else {
            return 0
        }
        return resolved.offset
    }
}
