//
//  MachOFile+ObjectiveC.swift
//
//
//  Created by p-x9 on 2024/08/01
//
//

import Foundation
@_spi(Support) import MachOKit
internal import MachOKitExtensions

extension MachOFile {
    public struct ObjectiveC: ObjCSectionRepresentable {
        private let machO: MachOFile

        init(machO: MachOFile) {
            self.machO = machO
        }
    }

    public var objc: ObjectiveC {
        .init(machO: self)
    }
}

extension MachOFile.ObjectiveC {
    public var imageInfo: ObjCImageInfo? {
        let __objc_imageinfo: any SectionProtocol
        if machO.is64Bit,
           let section = machO.findObjCSection64(for: .__objc_imageinfo) {
            __objc_imageinfo = section
        } else if let section = machO.findObjCSection32(for: .__objc_imageinfo) {
            __objc_imageinfo = section
        } else {
            return nil
        }

        guard let fileSlice = machO._fileSliceForSection(section: __objc_imageinfo) else {
            return nil
        }
        return fileSlice.read(offset: 0)
    }
}

extension MachOFile.ObjectiveC {
    public var methods: MachOFile.ObjCMethodLists? {
        let loadCommands = machO.loadCommands

        let __objc_methlist: any SectionProtocol
        if let text = loadCommands.text64,
           let section = text.__objc_methlist(in: machO) {
            __objc_methlist = section
        } else if let text = loadCommands.text,
                  let section = text.__objc_methlist(in: machO) {
            __objc_methlist = section
        } else {
            return nil
        }

        // A section that claims more bytes than the file holds reads as no
        // method lists.
        guard let offset = machO._startOffset(of: __objc_methlist),
              let size = Int(exactly: __objc_methlist.unsignedSize),
              let data = MappedFileBytes(of: machO).readDataInFile(
                offset: numericCast(__objc_methlist.offset + machO.headerStartOffset),
                length: size
              ) else {
            return nil
        }

        return .init(
            data: data,
            offset: offset,
            align: __objc_methlist.align,
            is64Bit: machO.is64Bit
        )
    }
}

extension MachOFile.ObjectiveC {
    public var protocols64: [ObjCProtocol64]? {
        guard machO.is64Bit else { return nil }

        guard let __objc_protolist = machO.findObjCSection64(
            for: .__objc_protolist
        ) else { return nil }

        guard let protocols: [ObjCProtocol64] = _readProtocols(
            from: __objc_protolist,
            in: machO
        ) else { return nil }

        return protocols
    }

    public var protocols32: [ObjCProtocol32]? {
        guard !machO.is64Bit else { return nil }

        guard let __objc_protolist = machO.findObjCSection32(
            for: .__objc_protolist
        ) else { return nil }

        guard let protocols: [ObjCProtocol32] = _readProtocols(
            from: __objc_protolist,
            in: machO
        ) else { return nil }

        return protocols
    }
}

extension MachOFile.ObjectiveC {
    public var classes64: [ObjCClass64]? {
        guard machO.is64Bit else { return nil }

        guard let __objc_classlist = machO.findObjCSection64(
            for: .__objc_classlist
        ) else { return nil }

        guard let classes: [ObjCClass64] = _readClasses(
            from: __objc_classlist,
            in: machO
        ) else { return nil }

        return classes
    }

    public var classes32: [ObjCClass32]? {
        guard !machO.is64Bit else { return nil }

        guard let __objc_classlist = machO.findObjCSection32(
            for: .__objc_classlist
        ) else { return nil }

        guard let classes: [ObjCClass32] = _readClasses(
            from: __objc_classlist,
            in: machO
        ) else { return nil }

        return classes
    }

    public var nonLazyClasses64: [ObjCClass64]? {
        guard machO.is64Bit else { return nil }

        guard let __objc_nlclslist = machO.findObjCSection64(
            for: .__objc_nlclslist
        ) else { return nil }

        guard let classes: [ObjCClass64] = _readClasses(
            from: __objc_nlclslist,
            in: machO
        ) else { return nil }

        return classes
    }

    public var nonLazyClasses32: [ObjCClass32]? {
        guard !machO.is64Bit else { return nil }

        guard let __objc_nlclslist = machO.findObjCSection32(
            for: .__objc_nlclslist
        ) else { return nil }

        guard let classes: [ObjCClass32] = _readClasses(
            from: __objc_nlclslist,
            in: machO
        ) else { return nil }

        return classes
    }
}

extension MachOFile.ObjectiveC {
    public var categories64: [ObjCCategory64]? {
        guard machO.is64Bit else { return nil }

        guard let __objc_catlist = machO.findObjCSection64(
            for: .__objc_catlist
        ) else { return nil }

        guard let categories: [ObjCCategory64] = _readCategories(
            from: __objc_catlist,
            in: machO
        ) else { return nil }

        return categories
    }

    public var categories32: [ObjCCategory32]? {
        guard !machO.is64Bit else { return nil }

        guard let __objc_catlist = machO.findObjCSection32(
            for: .__objc_catlist
        ) else { return nil }

        guard let categories: [ObjCCategory32] = _readCategories(
            from: __objc_catlist,
            in: machO
        ) else { return nil }

        return categories
    }

    public var nonLazyCategories64: [ObjCCategory64]? {
        guard machO.is64Bit else { return nil }

        guard let __objc_nlcatlist = machO.findObjCSection64(
            for: .__objc_nlcatlist
        ) else { return nil }

        guard let categories: [ObjCCategory64] = _readCategories(
            from: __objc_nlcatlist,
            in: machO
        ) else { return nil }

        return categories
    }

    public var nonLazyCategories32: [ObjCCategory32]? {
        guard !machO.is64Bit else { return nil }

        guard let __objc_nlcatlist = machO.findObjCSection32(
            for: .__objc_nlcatlist
        ) else { return nil }

        guard let categories: [ObjCCategory32] = _readCategories(
            from: __objc_nlcatlist,
            in: machO
        ) else { return nil }

        return categories
    }
}

extension MachOFile.ObjectiveC {
    public var categories2_64: [ObjCCategory64]? {
        guard machO.is64Bit else { return nil }

        guard let __objc_catlist = machO.findObjCSection64(
            for: .__objc_catlist2
        ) else { return nil }

        guard let categories: [ObjCCategory64] = _readCategories(
            from: __objc_catlist,
            in: machO,
            isCatlist2: true
        ) else { return nil }

        return categories
    }

    public var categories2_32: [ObjCCategory32]? {
        guard !machO.is64Bit else { return nil }

        guard let __objc_catlist = machO.findObjCSection32(
            for: .__objc_catlist2
        ) else { return nil }

        guard let categories: [ObjCCategory32] = _readCategories(
            from: __objc_catlist,
            in: machO,
            isCatlist2: true
        ) else { return nil }

        return categories
    }
}

extension MachOFile.ObjectiveC {
    func _readCategories<
        Categgory: ObjCCategoryProtocol
    >(
        from section: any SectionProtocol,
        in machO: MachOFile,
        isCatlist2: Bool = false
    ) -> [Categgory]? {
        guard let fileSlice = machO._fileSliceForSection(section: section),
              let data = fileSlice.readDataInFile(offset: 0, length: fileSlice.size),
              let offset = machO._startOffset(of: section) else {
            return nil
        }

        typealias Pointer = Categgory.Layout.Pointer
        let pointerSize: Int = MemoryLayout<Pointer>.size
        let sequnece: DataSequence<Pointer> = .init(
            data: data,
            numberOfElements: data.count / pointerSize
        )

        return sequnece.enumerated()
            .map { i, value in
                UnresolvedValue(
                    fieldOffset: offset + pointerSize * i,
                    value: numericCast(value)
                )
            }
            .compactMap { unresolved in
                guard let resolved = machO.resolveRebase(unresolved) else { return nil }

                guard let (fileBytes, fileOffset) = machO.fileBytesAndOffset(forResolvedValue: resolved) else {
                    return nil
                }

                guard let layout: Categgory.Layout = fileBytes.read(offset: fileOffset) else { return nil }
                return .init(
                    layout: layout,
                    offset: numericCast(resolved.offset),
                    isCatlist2: isCatlist2
                )
            }
    }

    func _readClasses<
        Class: ObjCClassProtocol
    >(
        from section: any SectionProtocol,
        in machO: MachOFile
    ) -> [Class]? {
        guard let fileSlice = machO._fileSliceForSection(section: section),
              let data = fileSlice.readDataInFile(offset: 0, length: fileSlice.size),
              let offset = machO._startOffset(of: section) else {
            return nil
        }

        typealias Pointer = Class.Layout.Pointer
        let pointerSize: Int = MemoryLayout<Pointer>.size
        let sequnece: DataSequence<Pointer> = .init(
            data: data,
            numberOfElements: data.count / pointerSize
        )

        return sequnece.enumerated()
            .map { i, value in
                UnresolvedValue(
                    fieldOffset: offset + pointerSize * i,
                    value: numericCast(value)
                )
            }
            .compactMap { unresolved in
                guard let resolved = machO.resolveRebase(unresolved) else { return nil }

                guard let (fileBytes, fileOffset) = machO.fileBytesAndOffset(forResolvedValue: resolved) else {
                    return nil
                }

                guard let layout: Class.Layout = fileBytes.read(offset: fileOffset) else { return nil }
                return .init(
                    layout: layout,
                    offset: numericCast(resolved.offset)
                )
            }
    }

    func _readProtocols<
        Protocol: ObjCProtocolProtocol
    >(
        from section: any SectionProtocol,
        in machO: MachOFile
    ) -> [Protocol]? {
        guard let fileSlice = machO._fileSliceForSection(section: section),
              let data = fileSlice.readDataInFile(offset: 0, length: fileSlice.size),
              let offset = machO._startOffset(of: section) else {
            return nil
        }

        typealias Pointer = Protocol.Layout.Pointer
        let pointerSize: Int = MemoryLayout<Pointer>.size
        let sequnece: DataSequence<Pointer> = .init(
            data: data,
            numberOfElements: data.count / pointerSize
        )

        return sequnece.enumerated()
            .map { i, value in
                UnresolvedValue(
                    fieldOffset: offset + pointerSize * i,
                    value: numericCast(value)
                )
            }
            .compactMap { unresolved in
                guard let resolved = machO.resolveRebase(unresolved) else { return nil }

                guard let (fileBytes, fileOffset) = machO.fileBytesAndOffset(forResolvedValue: resolved) else {
                    return nil
                }

                guard let layout: Protocol.Layout = fileBytes.read(offset: fileOffset) else { return nil }
                return .init(
                    layout: layout,
                    offset: numericCast(resolved.offset)
                )
            }
    }
}

// `SectionProtocol` and `SegmentCommandProtocol` convert a header's unsigned
// fields to `Int` and trap where one does not fit, which a damaged header can
// make any of them do. What is read out of a file goes through their
// `unsigned…` forms.
extension MachOFile {
    /// Where `section` starts, counted as `UnresolvedValue.fieldOffset` is:
    /// from the shared region's start in a dyld cache, from the image's start
    /// in a file of its own.
    fileprivate func _startOffset(of section: any SectionProtocol) -> Int? {
        guard let cache else { return Int(exactly: section.unsignedOffset) }
        let (offset, overflow) = section.unsignedAddress
            .subtractingReportingOverflow(cache.mainCacheHeader.sharedRegionStart)
        return overflow ? nil : Int(exactly: offset)
    }

    fileprivate func _fileSliceForSection(
        section: any SectionProtocol
    ) -> MappedFileBytes? {
        let text: (any SegmentCommandProtocol)? = loadCommands.text64 ?? loadCommands.text
        guard let text, let size = Int(exactly: section.unsignedSize) else { return nil }

        let fileBytes = MappedFileBytes(of: self)
        let maxFileOffsetToCheck = Int(
            truncatingIfNeeded: text.unsignedFileOffset
                &+ section.unsignedAddress
                &- text.unsignedVirtualMemoryAddress
        )
        let isWithinFileRange: Bool = fileBytes.size >= maxFileOffsetToCheck

        // 1) text.vmaddr < linkedit.vmaddr
        // 2) fileoff_diff <= vmaddr_diff
        // 3) If both exist in the same file
        //    text.fileoff < linkedit.fileoff <= text.fileoff + vmaddr_diff
        // 4) if the file's size < text.fileoff + vmaddr_diff
        //    both exist in the same file

        // The linkedit data in iOS is stored together in a separate, independent cache.
        // (.0x.linkeditdata)
        //
        // The file mapping the section's address is looked up among the cache's
        // own files, whose mappings MachOKit made when it opened them: mapping
        // it again took a descriptor per file, and a cache has 80-odd files.
        if isLoadedFromDyldCache && !isWithinFileRange {
            guard let (cache, fileOffset) = cacheAndFileOffset(
                for: section.unsignedAddress
            ) else {
                return nil
            }
            return MappedFileBytes(of: cache).slice(
                offset: fileOffset,
                length: size
            )
        } else {
            return fileBytes.slice(
                offset: numericCast(headerStartOffset + section.offset),
                length: size
            )
        }
    }
}
