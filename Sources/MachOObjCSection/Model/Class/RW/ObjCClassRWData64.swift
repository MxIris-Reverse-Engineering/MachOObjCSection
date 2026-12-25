//
//  ObjCClassRWData64.swift
//  MachOObjCSection
//
//  Created by p-x9 on 2024/10/27
//  
//

import Foundation
import MachOKit

// https://github.com/apple-oss-distributions/objc4/blob/01edf1705fbc3ff78a423cd21e03dfc21eb4d780/runtime/objc-runtime-new.h#L2313
public struct ObjCClassRWData64: LayoutWrapper, ObjCClassRWDataProtocol {
    public typealias Pointer = UInt64
    public typealias ObjCClassROData = ObjCClassROData64
    public typealias ObjCClassRWDataExt = ObjCClassRWDataExt64

    public struct Layout: _ObjCClassRWDataLayoutProtocol {
        public let flags: UInt32
        public let witness: UInt16
        public let index: UInt16
        public let ro_or_rw_ext: Pointer

        /// Always 0: not every class has it, so it is not read. See
        /// ``allocatedSize``.
        public let firstSubclass: Pointer
        /// Always 0: not every class has it, so it is not read. See
        /// ``allocatedSize``.
        public let nextSiblingClass: Pointer
    }

    public var layout: Layout
    public var offset: Int

    @_spi(Core)
    public init(layout: Layout, offset: Int) {
        self.layout = layout
        self.offset = offset
    }
}

extension ObjCClassRWData64.Layout {
    /// How much of its `class_rw_t` every class has: up to and including
    /// `ro_or_rw_ext`. On macOS 27 the runtime allocates no more for a class,
    /// and the whole for a metaclass alone; what follows is other memory's, or
    /// cannot be read at all.
    static let allocatedSize = 16

    /// Reads the first ``allocatedSize`` bytes at `pointer`, and nothing past
    /// them.
    init(readingAllocatedPartAt pointer: UnsafeRawPointer) {
        self.init(
            flags: pointer.load(as: UInt32.self),
            witness: pointer.load(fromByteOffset: 4, as: UInt16.self),
            index: pointer.load(fromByteOffset: 6, as: UInt16.self),
            ro_or_rw_ext: pointer.load(fromByteOffset: 8, as: UInt64.self),
            firstSubclass: 0,
            nextSiblingClass: 0
        )
    }
}
