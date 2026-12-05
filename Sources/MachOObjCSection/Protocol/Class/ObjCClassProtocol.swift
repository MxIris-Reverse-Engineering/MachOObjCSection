//
//  ObjCClassProtocol.swift
//
//
//  Created by p-x9 on 2024/08/06
//  
//

import Foundation
@_spi(Support) import MachOKit
import MachOObjCSectionC
internal import MachOKitExtensions

public protocol ObjCClassProtocol: _FixupResolvable
where LayoutField == ObjCClassLayoutField,
      Layout: _ObjCClassLayoutProtocol
{
    associatedtype ClassROData: LayoutWrapper, ObjCClassRODataProtocol where ClassROData.Layout.Pointer == Layout.Pointer
    associatedtype ClassRWData: LayoutWrapper, ObjCClassRWDataProtocol where ClassRWData.Layout.Pointer == Layout.Pointer, ClassRWData.ObjCClassROData == ClassROData

    // var layout: Layout { get }
    var offset: Int { get }

    @_spi(Core)
    init(layout: Layout, offset: Int)

    func metaClass(in machO: MachOFile) -> (MachOFile, Self)?
    func superClass(in machO: MachOFile) -> (MachOFile, Self)?
    func superClassName(in machO: MachOFile) -> String?
    func classROData(in machO: MachOFile) -> ClassROData?

    func hasRWPointer(in machO: MachOImage) -> Bool

    func metaClass(in machO: MachOImage) -> (MachOImage, Self)?
    func superClass(in machO: MachOImage) -> (MachOImage, Self)?
    func superClassName(in machO: MachOImage) -> String?
    func classROData(in machO: MachOImage) -> ClassROData?
    func classRWData(in machO: MachOImage) -> ClassRWData?

    func version(in machO: MachOFile) -> Int32
    func version(in machO: MachOImage) -> Int32
}

extension ObjCClassProtocol {
    public func version(for data: ClassROData) -> Int32 {
        data.isMetaClass ? 7 : 0
    }
}

extension ObjCClassProtocol {
    // https://github.com/apple-oss-distributions/objc4/blob/89543e2c0f67d38ca5211cea33f42c51500287d5/runtime/objc-runtime-new.h#L2998C10-L2998C21
    // https://github.com/swiftlang/swift/blob/main/docs/ObjCInterop.md
    // https://github.com/swiftlang/swift/blob/643cbd15e637ece615b911cce1e1bf96a28297e3/lib/IRGen/GenClass.cpp#L2613
    public var isStubClass: Bool {
        let isa = layout.isa
        return 1 <= isa && isa < 16
    }
}

extension ObjCClassProtocol {
    /// class is a Swift class from the pre-stable Swift ABI
    public var isSwiftLegacy: Bool {
        layout.dataVMAddrAndFastFlags & numericCast(FAST_IS_SWIFT_LEGACY) != 0
    }

    /// class is a Swift class from the stable Swift ABI
    public var isSwiftStable: Bool {
        layout.dataVMAddrAndFastFlags & numericCast(FAST_IS_SWIFT_STABLE) != 0
    }

    public var isSwift: Bool {
        isSwiftStable || isSwiftLegacy
    }
}

// Upstream 0.10.0 took `swiftClassFlags` out of `Layout` and reads it here, past
// the end of the layout. The fork keeps the field in `Layout`, where
// MachOSwiftSection reads it, so both overloads answer from the layout already
// read: `MemoryLayout<Layout>.size` takes the field in and is no longer where
// it starts.
extension ObjCClassProtocol {
    /// Flags of a Swift class (`swiftClassFlags` in `objc_class`).
    ///
    /// This field is only present if the class is a Swift class (has the Swift fast bits set).
    /// - Returns: `nil` if the class is not a Swift class.
    public func swiftClassFlags(in machO: MachOFile) -> UInt32? {
        guard isSwift else { return nil }
        return layout.swiftClassFlags
    }

    /// Flags of a Swift class (`swiftClassFlags` in `objc_class`).
    ///
    /// This field is only present if the class is a Swift class (has the Swift fast bits set).
    /// - Returns: `nil` if the class is not a Swift class.
    public func swiftClassFlags(in machO: MachOImage) -> UInt32? {
        guard isSwift else { return nil }
        return layout.swiftClassFlags
    }
}

extension ObjCClassProtocol {
    public func metaClass(in machO: MachOFile) -> (MachOFile, Self)? {
        _readClass(
            field: .isa,
            in: machO
        )
    }

    public func superClass(in machO: MachOFile) -> (MachOFile, Self)? {
        _readClass(
            field: .superclass,
            in: machO
        )
    }

    public func superClassName(in machO: MachOFile) -> String? {
        _readClassName(
            field: .superclass,
            in: machO
        )
    }
}

extension ObjCClassProtocol {
    public func metaClass(in machO: MachOImage) -> (MachOImage, Self)? {
        guard layout.isa > 0 else { return nil }
        let strippedISA = machO.stripPointerTags(of: numericCast(layout.isa))
        guard let ptr = UnsafeRawPointer(bitPattern: UInt(strippedISA)) else {
            return nil
        }

        var targetMachO = machO
        if !targetMachO.contains(ptr: ptr) {
            guard let _targetMachO = machO.resolveImage(containing: ptr) else {
                return nil
            }
            targetMachO = _targetMachO
        }

        let offset: Int = Int(bitPattern: ptr) - Int(bitPattern: targetMachO.ptr)

        let layout = ptr.assumingMemoryBound(to: Layout.self).pointee
        let cls: Self = .init(layout: layout, offset: offset)

        return (targetMachO, cls)
    }

    public func superClass(in machO: MachOImage) -> (MachOImage, Self)? {
        guard layout.superclass > 0 else { return nil }
        let strippedSuperclass = machO.stripPointerTags(of: numericCast(layout.superclass))
        guard let ptr = UnsafeRawPointer(bitPattern: UInt(strippedSuperclass)) else {
            return nil
        }

        var targetMachO = machO
        if !targetMachO.contains(ptr: ptr) {
            guard let _targetMachO = machO.resolveImage(containing: ptr) else {
                return nil
            }
            targetMachO = _targetMachO
        }

        let offset: Int = Int(bitPattern: ptr) - Int(bitPattern: targetMachO.ptr)

        let layout = ptr.assumingMemoryBound(to: Layout.self).pointee
        let cls: Self = .init(layout: layout, offset: offset)

        return (targetMachO, cls)
    }

    public func superClassName(in machO: MachOImage) -> String? {
        guard let (machO, superCls) = superClass(in: machO) else {
            return nil
        }

        var data: ClassROData?
        if let _data = superCls.classROData(in: machO) {
            data = _data
        }
        if let rw = superCls.classRWData(in: machO) {
            if let _data = rw.classROData(in: machO) {
                data = _data
            }
            if let ext = rw.ext(in: machO),
               let _data = ext.classROData(in: machO) {
                data = _data
            }
        }
        return data?.name(in: machO)
    }
}

extension ObjCClassProtocol {
    @available(*, deprecated, renamed: "metaClass(in:)", message: "Use `metaClass(in:)` that returns machO that contains class")
    public func metaClass(in machO: MachOFile) -> Self? {
        guard let (_, cls) = self.metaClass(in: machO) else {
            return nil
        }
        return cls
    }

    @available(*, deprecated, renamed: "superClass(in:)", message: "Use `superClass(in:)` that returns machO that contains class")
    public func superClass(in machO: MachOFile) -> Self? {
        guard let (_, cls) = self.superClass(in: machO) else {
            return nil
        }
        return cls
    }

    @available(*, deprecated, renamed: "metaClass(in:)", message: "Use `metaClass(in:)` that returns machO that contains class")
    func metaClass(in machO: MachOImage) -> Self? {
        guard let (targetMachO, cls) = self.metaClass(in: machO) else { return nil }
        let diff = Int(bitPattern: targetMachO.ptr) - Int(bitPattern: machO.ptr)
        return .init(
            layout: cls.layout,
            offset: cls.offset + diff
        )
    }

    @available(*, deprecated, renamed: "superClass(in:)", message: "Use `superClass(in:)` that returns machO that contains class")
    func superClass(in machO: MachOImage) -> Self? {
        guard let (targetMachO, cls) = self.superClass(in: machO) else { return nil }
        let diff = Int(bitPattern: targetMachO.ptr) - Int(bitPattern: machO.ptr)
        return .init(
            layout: cls.layout,
            offset: cls.offset + diff
        )
    }
}

extension ObjCClassProtocol {
    static func _readClassName(
        resolved: ResolvedValue,
        in machO: MachOFile,
        allowsStubClass: Bool = true
    ) -> String? {
        guard let (fileHandle, fileOffset) = machO.fileHandleAndOffset(forResolvedValue: resolved) else {
            return nil
        }

        guard let layout: Layout = fileHandle.read(offset: fileOffset) else { return nil }
        let cls: Self = .init(
            layout: layout,
            offset: numericCast(resolved.offset)
        )
        if !allowsStubClass, cls.isStubClass {
            return nil
        }
        // NOTE: In practice, you need to resolve the machO file to which the class belongs.
        // However, since the correct cache file handle is used internally, this is not a problem.
        guard let data = cls.classROData(in: machO) else {
            return nil
        }
        return data.name(in: machO)
    }

    private func _readClass(
        field: LayoutField,
        in machO: MachOFile
    ) -> (MachOFile, Self)? {
        // Nothing to read for a null slot or a class bound in from another
        // image; a class this image binds to itself does resolve.
        guard let resolved = machO.resolveRebase(unresolvedValue(of: field)) else { return nil }

        guard let (fileHandle, fileOffset) = machO.fileHandleAndOffset(forResolvedValue: resolved) else {
            return nil
        }

        var targetMachO = machO
        if !targetMachO.contains(unslidAddress: resolved.address),
           let cache = machO.cache(for: resolved.address),
           let machO = cache.machO(containing: resolved.address) {
            targetMachO = machO
        }

        guard let layout: Layout = fileHandle.read(offset: fileOffset) else { return nil }
        let cls: Self = .init(
            layout: layout,
            offset: numericCast(resolved.offset)
        )
        return (targetMachO, cls)
    }

    private func _readClassName(
        field: LayoutField,
        in machO: MachOFile
    ) -> String? {
        // A bind slot of an LC_DYLD_INFO(_ONLY) file holds zero, so the slot's
        // value cannot tell a null class from a bound one.
        if let resolved = machO.resolveRebase(unresolvedValue(of: field)),
           let name = Self._readClassName(
               resolved: resolved,
               in: machO
           ) {
            return name
        }

        if let bindSymbolName = resolveBind(field, in: machO) {
            return bindSymbolName
                .replacingOccurrences(of: "_OBJC_CLASS_$_", with: "")
        }

        return nil
    }
}
