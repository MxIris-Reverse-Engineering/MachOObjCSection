//
//  ObjCDump.swift
//
//
//  Created by p-x9 on 2024/09/28
//
//

import Foundation
import MachOKit
import ObjCDump

/// Options that control how Objective-C class and category metadata is converted.
public struct ObjCInfoOptions: Sendable {
    /// Options used when converting protocols referenced by classes and categories.
    public var protocolInfoOptions: ObjCProtocolInfoOptions

    /// Creates options for Objective-C class and category metadata conversion.
    ///
    /// - Parameter protocolInfoOptions: Options used for protocols referenced from
    ///   a class or category protocol list.
    public init(
        protocolInfoOptions: ObjCProtocolInfoOptions = .recursive
    ) {
        self.protocolInfoOptions = protocolInfoOptions
    }

    /// Preserves the default behavior and expands referenced protocols recursively.
    public static let recursive = ObjCInfoOptions()

    /// Uses the protocol detail level needed for Objective-C header dumps.
    ///
    /// Header declarations need the names of directly adopted protocols, but they
    /// do not need to recursively materialize those protocols' members.
    public static let headerDump = ObjCInfoOptions(
        protocolInfoOptions: .directProtocolNames
    )
}

/// Options that control how Objective-C protocol metadata is converted.
public struct ObjCProtocolInfoOptions: Sendable {
    /// Controls how far referenced protocols are followed.
    public enum Traversal: Sendable {
        /// Expands referenced protocols recursively.
        case recursive

        /// Expands referenced protocols up to the specified number of reference edges.
        ///
        /// A depth of `0` does not include referenced protocols. A depth of `1`
        /// includes only directly referenced protocols.
        case depth(Int)
    }

    /// Controls how much information is materialized for referenced protocols.
    public enum ReferencedProtocolInfo: Sendable {
        /// Materializes full protocol information, including members and references.
        case full

        /// Materializes only the protocol name.
        case nameOnly
    }

    /// The traversal strategy used for protocols referenced by the current protocol.
    public var traversal: Traversal

    /// The amount of information to materialize for each referenced protocol.
    public var referencedProtocolInfo: ReferencedProtocolInfo

    /// Creates options for Objective-C protocol metadata conversion.
    ///
    /// - Parameters:
    ///   - traversal: How far referenced protocols should be followed.
    ///   - referencedProtocolInfo: How much information should be materialized for
    ///     each referenced protocol that is included by `traversal`.
    public init(
        traversal: Traversal = .recursive,
        referencedProtocolInfo: ReferencedProtocolInfo = .full
    ) {
        self.traversal = traversal
        self.referencedProtocolInfo = referencedProtocolInfo
    }

    /// Preserves the default behavior and expands referenced protocols recursively.
    public static let recursive = ObjCProtocolInfoOptions()

    /// Includes direct protocol references as name-only protocol information.
    ///
    /// For a protocol, this keeps the protocol's own members but represents directly
    /// referenced protocols by name only. For a class or category, pass this value
    /// to ``ObjCInfoOptions/init(protocolInfoOptions:)`` to apply the same policy
    /// to adopted protocols.
    public static let directProtocolNames = ObjCProtocolInfoOptions(
        traversal: .depth(1),
        referencedProtocolInfo: .nameOnly
    )
}

extension ObjCProtocolInfoOptions {
    fileprivate func nextForReferencedProtocol() -> ObjCProtocolInfoOptions? {
        switch traversal {
        case .recursive:
            return self
        case let .depth(depth):
            guard depth > 0 else { return nil }
            var next = self
            next.traversal = .depth(depth - 1)
            return next
        }
    }
}

// MARK: - IVar
extension ObjCIvarProtocol {
    public func info(in machO: MachOFile) -> ObjCIvarInfo? {
        guard let name = name(in: machO),
              let type = type(in: machO),
              let offset = offset(in: machO) else {
            return nil
        }
        return .init(
            name: name,
            typeEncoding: type,
            offset: numericCast(offset)
        )
    }

    public func info(in machO: MachOImage) -> ObjCIvarInfo? {
        let name = name(in: machO)
        guard let type = type(in: machO),
              let offset = offset(in: machO) else {
            return nil
        }
        return .init(
            name: name,
            typeEncoding: type,
            offset: numericCast(offset)
        )
    }
}

// MARK: - Property
extension ObjCProperty {
    public func info(
        isClassProperty: Bool = false
    ) -> ObjCPropertyInfo {
       .init(
            name: name,
            attributesString: attributes,
            isClassProperty: isClassProperty
        )
    }
}

// MARK: - Method
extension ObjCMethod {
    public func info(
        isClassMethod: Bool = false
    ) -> ObjCMethodInfo {
        .init(
            name: name,
            typeEncoding: types,
            isClassMethod: isClassMethod,
            imp: imp,
        )
    }
}

// MARK: - Protocol
extension ObjCProtocolProtocol {
    public func info(
        in machO: MachOFile,
        options: ObjCProtocolInfoOptions = .recursive
    ) -> ObjCProtocolInfo? {
        let name = mangledName(in: machO)

        let protocols = referencedProtocolInfos(in: machO, options: options)

        let classPropertiesList = classPropertyList(in: machO)
        let classProperties = classPropertiesList?
            .properties(in: machO)
            .compactMapToExactCapacity { $0.info(isClassProperty: true) } ?? []

        let propertiesList = instancePropertyList(in: machO)
        let properties = propertiesList?
            .properties(in: machO)
            .compactMapToExactCapacity { $0.info(isClassProperty: false) } ?? []

        let classMethodsList = classMethodList(in: machO)
        let classMethods = classMethodsList?
            .methods(in: machO)?
            .compactMapToExactCapacity { $0.info(isClassMethod: true) } ?? []

        let methodsList = instanceMethodList(in: machO)
        let methods = methodsList?
            .methods(in: machO)?
            .compactMapToExactCapacity { $0.info(isClassMethod: false) } ?? []

        let optionalClassMethodsList = optionalClassMethodList(in: machO)
        let optionalClassMethods = optionalClassMethodsList?
            .methods(in: machO)?
            .compactMapToExactCapacity { $0.info(isClassMethod: true) } ?? []

        let optionalMethodsList = optionalInstanceMethodList(in: machO)
        let optionalMethods = optionalMethodsList?
            .methods(in: machO)?
            .compactMapToExactCapacity { $0.info(isClassMethod: false) } ?? []

        // Note:
        // `Objective-C` protocol does not currently support optional properties
        // https://github.com/apple-oss-distributions/objc4/blob/01edf1705fbc3ff78a423cd21e03dfc21eb4d780/runtime/objc-runtime-new.mm#L5255

        return .init(
            name: name,
            protocols: protocols,
            classProperties: classProperties,
            properties: properties,
            classMethods: classMethods,
            methods: methods,
            optionalClassProperties: [],
            optionalProperties: [],
            optionalClassMethods: optionalClassMethods,
            optionalMethods: optionalMethods
        )
    }

    public func info(
        in machO: MachOImage,
        options: ObjCProtocolInfoOptions = .recursive
    ) -> ObjCProtocolInfo? {
        let name = mangledName(in: machO)

        let protocols = referencedProtocolInfos(in: machO, options: options)

        let classPropertiesList = classPropertyList(in: machO)
        let classProperties = classPropertiesList?
            .properties(in: machO)
            .compactMapToExactCapacity { $0.info(isClassProperty: true) } ?? []

        let propertiesList = instancePropertyList(in: machO)
        let properties = propertiesList?
            .properties(in: machO)
            .compactMapToExactCapacity { $0.info(isClassProperty: false) } ?? []

        let classMethodsList = classMethodList(in: machO)
        let classMethods = classMethodsList?
            .methods(in: machO)
            .compactMapToExactCapacity { $0.info(isClassMethod: true) } ?? []

        let methodsList = instanceMethodList(in: machO)
        let methods = methodsList?
            .methods(in: machO)
            .compactMapToExactCapacity { $0.info(isClassMethod: false) } ?? []

        let optionalClassMethodsList = optionalClassMethodList(in: machO)
        let optionalClassMethods = optionalClassMethodsList?
            .methods(in: machO)
            .compactMapToExactCapacity { $0.info(isClassMethod: true) } ?? []

        let optionalMethodsList = optionalInstanceMethodList(in: machO)
        let optionalMethods = optionalMethodsList?
            .methods(in: machO)
            .compactMapToExactCapacity { $0.info(isClassMethod: false) } ?? []

        // Note:
        // `Objective-C` protocol does not currently support optional properties
        // https://github.com/apple-oss-distributions/objc4/blob/01edf1705fbc3ff78a423cd21e03dfc21eb4d780/runtime/objc-runtime-new.mm#L5255

        return .init(
            name: name,
            protocols: protocols,
            classProperties: classProperties,
            properties: properties,
            classMethods: classMethods,
            methods: methods,
            optionalClassProperties: [],
            optionalProperties: [],
            optionalClassMethods: optionalClassMethods,
            optionalMethods: optionalMethods
        )
    }
}

extension ObjCProtocolProtocol {
    fileprivate func shallowInfo(in machO: MachOFile) -> ObjCProtocolInfo {
        .init(
            name: mangledName(in: machO),
            protocols: [],
            classProperties: [],
            properties: [],
            classMethods: [],
            methods: [],
            optionalClassProperties: [],
            optionalProperties: [],
            optionalClassMethods: [],
            optionalMethods: []
        )
    }

    fileprivate func shallowInfo(in machO: MachOImage) -> ObjCProtocolInfo {
        .init(
            name: mangledName(in: machO),
            protocols: [],
            classProperties: [],
            properties: [],
            classMethods: [],
            methods: [],
            optionalClassMethods: [],
            optionalMethods: []
        )
    }

    fileprivate func referenceInfo(
        in machO: MachOFile,
        options: ObjCProtocolInfoOptions
    ) -> ObjCProtocolInfo? {
        switch options.referencedProtocolInfo {
        case .full:
            return info(in: machO, options: options)
        case .nameOnly:
            return shallowInfo(in: machO)
        }
    }

    fileprivate func referenceInfo(
        in machO: MachOImage,
        options: ObjCProtocolInfoOptions
    ) -> ObjCProtocolInfo? {
        switch options.referencedProtocolInfo {
        case .full:
            return info(in: machO, options: options)
        case .nameOnly:
            return shallowInfo(in: machO)
        }
    }

    fileprivate func referencedProtocolInfos(
        in machO: MachOFile,
        options: ObjCProtocolInfoOptions
    ) -> [ObjCProtocolInfo] {
        guard let nextOptions = options.nextForReferencedProtocol() else {
            return []
        }
        return protocolList(in: machO)?
            .protocolInfos(in: machO, options: nextOptions) ?? []
    }

    fileprivate func referencedProtocolInfos(
        in machO: MachOImage,
        options: ObjCProtocolInfoOptions
    ) -> [ObjCProtocolInfo] {
        guard let nextOptions = options.nextForReferencedProtocol() else {
            return []
        }
        return protocolList(in: machO)?
            .protocolInfos(in: machO, options: nextOptions) ?? []
    }
}

extension ObjCProtocolListProtocol {
    fileprivate func referencedProtocolInfos(
        in machO: MachOFile,
        options: ObjCProtocolInfoOptions
    ) -> [ObjCProtocolInfo] {
        guard let nextOptions = options.nextForReferencedProtocol() else {
            return []
        }
        return protocolInfos(in: machO, options: nextOptions)
    }

    fileprivate func referencedProtocolInfos(
        in machO: MachOImage,
        options: ObjCProtocolInfoOptions
    ) -> [ObjCProtocolInfo] {
        guard let nextOptions = options.nextForReferencedProtocol() else {
            return []
        }
        return protocolInfos(in: machO, options: nextOptions)
    }

    fileprivate func protocolInfos(
        in machO: MachOFile,
        options: ObjCProtocolInfoOptions
    ) -> [ObjCProtocolInfo] {
        protocols(in: machO)?
            .compactMapToExactCapacity { $1.referenceInfo(in: $0, options: options) } ?? []
    }

    fileprivate func protocolInfos(
        in machO: MachOImage,
        options: ObjCProtocolInfoOptions
    ) -> [ObjCProtocolInfo] {
        protocols(in: machO)?
            .compactMapToExactCapacity { $1.referenceInfo(in: $0, options: options) } ?? []
    }
}

// MARK: - Class
extension ObjCClassProtocol {
    public func info(
        in machO: MachOFile,
        options: ObjCInfoOptions = .recursive
    ) -> ObjCClassInfo? {
        guard let data = classROData(in: machO),
              let (targetMachO, meta) = metaClass(in: machO),
              let metaData = meta.classROData(in: targetMachO),
              let name = data.name(in: machO) else {
            return nil
        }
        let imagePath = machO.imagePath

        // Cache `objcImageIndex` lookups so a class with multiple relative
        // list lists (protocol + property + method) only pays the dyld cache
        // header walk once. Classes with no relative list list never enter
        // these closures, so the lookup is skipped entirely.
        var _imageIndex: Int??
        var _targetMachOImageIndex: Int??
        func imageIndex() -> Int? {
            if let v = _imageIndex { return v }
            let v = machO.objcImageIndex
            _imageIndex = .some(v)
            return v
        }
        func targetMachOImageIndex() -> Int? {
            if let v = _targetMachOImageIndex { return v }
            let v = targetMachO.objcImageIndex
            _targetMachOImageIndex = .some(v)
            return v
        }

        let protocols = data
            .resolvedProtocolLists(in: machO, imageIndex: imageIndex())
            .flatMapToExactCapacity { (m, list) in
                list.referencedProtocolInfos(
                    in: m,
                    options: options.protocolInfoOptions
                )
            }

        let ivarList = data.ivarList(in: machO)
        let ivars = ivarList?
            .ivars(in: machO)?
            .compactMapToExactCapacity { $0.info(in: machO) } ?? []

        // Instance
        let properties = data
            .resolvedPropertyLists(in: machO, imageIndex: imageIndex())
            .flatMap { (m, list) in list.properties(in: m) }
            .compactMapToExactCapacity { $0.info(isClassProperty: false) }

        let methods = data
            .resolvedMethodLists(in: machO, imageIndex: imageIndex())
            .flatMap { (m, list) in list.methods(in: m) ?? [] }
            .compactMapToExactCapacity { $0.info(isClassMethod: false) }

        // Meta
        let classProperties = metaData
            .resolvedPropertyLists(in: targetMachO, imageIndex: targetMachOImageIndex())
            .flatMap { (m, list) in list.properties(in: m) }
            .compactMapToExactCapacity { $0.info(isClassProperty: true) }

        let classMethods = metaData
            .resolvedMethodLists(in: targetMachO, imageIndex: targetMachOImageIndex())
            .flatMap { (m, list) in list.methods(in: m) ?? [] }
            .compactMapToExactCapacity { $0.info(isClassMethod: true) }

        let superClassName = superClassName(in: machO)

        return .init(
            name: name,
            version: version(for: data),
            imageName: imagePath,
            instanceSize: numericCast(data.instanceSize),
            superClassName: superClassName,
            protocols: protocols,
            ivars: ivars,
            classProperties: classProperties,
            properties: properties,
            classMethods: classMethods,
            methods: methods
        )
    }

    public func name(in machO: MachOImage) -> String? {
        data(in: machO)?.data.name(in: machO)
    }

    private func data(in machO: MachOImage) -> (machO: MachOImage, data: ClassROData, metaData: ClassROData)? {
        guard let (targetMachO, meta) = metaClass(in: machO) else {
            return nil
        }
        let data: ClassROData
        let metaData: ClassROData

        if let _data = classROData(in: machO) {
            data = _data
        } else if let rw = classRWData(in: machO) {
            if let _data = rw.classROData(in: machO) {
                data = _data
            } else if let ext = rw.ext(in: machO),
                      let _data = ext.classROData(in: machO) {
                data = _data
            } else {
                return nil
            }
        } else {
            return nil
        }

        if let _data = meta.classROData(in: targetMachO) {
            metaData = _data
        } else if let rw = meta.classRWData(in: targetMachO) {
            if let _data = rw.classROData(in: targetMachO) {
                metaData = _data
            } else if let ext = rw.ext(in: targetMachO),
                      let _data = ext.classROData(in: targetMachO) {
                metaData = _data
            } else {
                return nil
            }
        } else {
            return nil
        }
        return (targetMachO, data, metaData)
    }

    public func info(
        in machO: MachOImage,
        options: ObjCInfoOptions = .recursive
    ) -> ObjCClassInfo? {
        guard let (targetMachO, data, metaData) = data(in: machO) else { return nil }

        guard let name = data.name(in: machO) else {
            return nil
        }

        // See `info(in: MachOFile)` for why these are cached locally.
        var _imageIndex: Int??
        var _targetMachOImageIndex: Int??
        func imageIndex() -> Int? {
            if let v = _imageIndex { return v }
            let v = machO.objcImageIndex
            _imageIndex = .some(v)
            return v
        }
        func targetMachOImageIndex() -> Int? {
            if let v = _targetMachOImageIndex { return v }
            let v = targetMachO.objcImageIndex
            _targetMachOImageIndex = .some(v)
            return v
        }

        let protocols = data
            .resolvedProtocolLists(in: machO, imageIndex: imageIndex())
            .flatMapToExactCapacity { (m, list) in
                list.referencedProtocolInfos(
                    in: m,
                    options: options.protocolInfoOptions
                )
            }

        let ivarList = data.ivarList(in: machO)
        let ivars = ivarList?
            .ivars(in: machO)?
            .compactMapToExactCapacity { $0.info(in: machO) } ?? []

        // Instance
        let properties = data
            .resolvedPropertyLists(in: machO, imageIndex: imageIndex())
            .flatMap { (m, list) in list.properties(in: m) }
            .compactMapToExactCapacity { $0.info(isClassProperty: false) }

        let methods = data
            .resolvedMethodLists(in: machO, imageIndex: imageIndex())
            .flatMap { (m, list) in list.methods(in: m) }
            .compactMapToExactCapacity { $0.info(isClassMethod: false) }

        // Meta
        let classProperties = metaData
            .resolvedPropertyLists(in: targetMachO, imageIndex: targetMachOImageIndex())
            .flatMap { (m, list) in list.properties(in: m) }
            .compactMapToExactCapacity { $0.info(isClassProperty: true) }

        let classMethods = metaData
            .resolvedMethodLists(in: targetMachO, imageIndex: targetMachOImageIndex())
            .flatMap { (m, list) in list.methods(in: m) }
            .compactMapToExactCapacity { $0.info(isClassMethod: true) }

        let superClassName = superClassName(in: machO)

        return .init(
            name: name,
            version: version(in: machO),
            imageName: machO.path,
            instanceSize: numericCast(data.layout.instanceSize),
            superClassName: superClassName,
            protocols: protocols,
            ivars: ivars,
            classProperties: classProperties,
            properties: properties,
            classMethods: classMethods,
            methods: methods
        )
    }
}

// MARK: Category
extension ObjCCategoryProtocol {
    public func info(
        in machO: MachOImage,
        options: ObjCInfoOptions = .recursive
    ) -> ObjCCategoryInfo? {
        guard let name = name(in: machO),
              let className = className(in: machO) else {
            return nil
        }

        let protocols = protocolList(in: machO)?
            .referencedProtocolInfos(
                in: machO,
                options: options.protocolInfoOptions
            ) ?? []

        // Instance
        let propertiesList = instancePropertyList(in: machO)
        let properties = propertiesList?
            .properties(in: machO)
            .compactMapToExactCapacity { $0.info(isClassProperty: false) } ?? []

        let methodsList = instanceMethodList(in: machO)
        let methods = methodsList?
            .methods(in: machO)
            .compactMapToExactCapacity { $0.info(isClassMethod: false) } ?? []

        // Meta
        let classPropertiesList = classPropertyList(in: machO)
        let classProperties = classPropertiesList?
            .properties(in: machO)
            .compactMapToExactCapacity { $0.info(isClassProperty: true) } ?? []

        let classMethodsList = classMethodList(in: machO)
        let classMethods = classMethodsList?
            .methods(in: machO)
            .compactMapToExactCapacity { $0.info(isClassMethod: true) } ?? []

        return .init(
            name: name,
            className: className,
            protocols: protocols,
            classProperties: classProperties,
            properties: properties,
            classMethods: classMethods,
            methods: methods
        )
    }

    public func info(
        in machO: MachOFile,
        options: ObjCInfoOptions = .recursive
    ) -> ObjCCategoryInfo? {
        guard let name = name(in: machO),
              let className = className(in: machO) else {
            return nil
        }

        let protocols = protocolList(in: machO)?
            .referencedProtocolInfos(
                in: machO,
                options: options.protocolInfoOptions
            ) ?? []

        // Instance
        let propertiesList = instancePropertyList(in: machO)
        let properties = propertiesList?
            .properties(in: machO)
            .compactMapToExactCapacity { $0.info(isClassProperty: false) } ?? []

        let methodsList = instanceMethodList(in: machO)
        let methods = methodsList?
            .methods(in: machO)?
            .compactMapToExactCapacity { $0.info(isClassMethod: false) } ?? []

        // Meta
        let classPropertiesList = classPropertyList(in: machO)
        let classProperties = classPropertiesList?
            .properties(in: machO)
            .compactMapToExactCapacity { $0.info(isClassProperty: true) } ?? []

        let classMethodsList = classMethodList(in: machO)
        let classMethods = classMethodsList?
            .methods(in: machO)?
            .compactMapToExactCapacity { $0.info(isClassMethod: true) } ?? []

        return .init(
            name: name,
            className: className,
            protocols: protocols,
            classProperties: classProperties,
            properties: properties,
            classMethods: classMethods,
            methods: methods
        )
    }
}

// MARK: - Relative list resolution

// Note:
// When a relative list list exists for a given list kind, the corresponding
// regular list is guaranteed to be nil. The helpers below therefore consult
// the relative list list first and only fall back to the regular list when
// no relative list list is present.
fileprivate extension ObjCClassRODataProtocol {
    func resolvedMethodLists(
        in machO: MachOFile,
        imageIndex: @autoclosure () -> Int?
    ) -> [(MachOFile, ObjCMethodList)] {
        if let relative = methodRelativeListList(in: machO) {
            let resolved = relative.lists(in: machO, forImageIndex: imageIndex())
            if !resolved.isEmpty { return resolved }
        }
        return methodList(in: machO).map { [(machO, $0)] } ?? []
    }

    func resolvedPropertyLists(
        in machO: MachOFile,
        imageIndex: @autoclosure () -> Int?
    ) -> [(MachOFile, ObjCPropertyList)] {
        if let relative = propertyRelativeListList(in: machO) {
            let resolved = relative.lists(in: machO, forImageIndex: imageIndex())
            if !resolved.isEmpty { return resolved }
        }
        return propertyList(in: machO).map { [(machO, $0)] } ?? []
    }

    func resolvedProtocolLists(
        in machO: MachOFile,
        imageIndex: @autoclosure () -> Int?
    ) -> [(MachOFile, ObjCProtocolList)] {
        if let relative = protocolRelativeListList(in: machO) {
            let resolved = relative.lists(in: machO, forImageIndex: imageIndex())
            if !resolved.isEmpty { return resolved }
        }
        return protocolList(in: machO).map { [(machO, $0)] } ?? []
    }

    func resolvedMethodLists(
        in machO: MachOImage,
        imageIndex: @autoclosure () -> Int?
    ) -> [(MachOImage, ObjCMethodList)] {
        if let relative = methodRelativeListList(in: machO) {
            let resolved = relative.lists(in: machO, forImageIndex: imageIndex())
            if !resolved.isEmpty { return resolved }
        }
        return methodList(in: machO).map { [(machO, $0)] } ?? []
    }

    func resolvedPropertyLists(
        in machO: MachOImage,
        imageIndex: @autoclosure () -> Int?
    ) -> [(MachOImage, ObjCPropertyList)] {
        if let relative = propertyRelativeListList(in: machO) {
            let resolved = relative.lists(in: machO, forImageIndex: imageIndex())
            if !resolved.isEmpty { return resolved }
        }
        return propertyList(in: machO).map { [(machO, $0)] } ?? []
    }

    func resolvedProtocolLists(
        in machO: MachOImage,
        imageIndex: @autoclosure () -> Int?
    ) -> [(MachOImage, ObjCProtocolList)] {
        if let relative = protocolRelativeListList(in: machO) {
            let resolved = relative.lists(in: machO, forImageIndex: imageIndex())
            if !resolved.isEmpty { return resolved }
        }
        return protocolList(in: machO).map { [(machO, $0)] } ?? []
    }
}

// MARK: - Classes Without a Class Object
//
// Added by this fork for the host-supplied classes proposal, and kept to the
// end of the file so the upstream code above stays untouched. Some Swift
// classes with an Objective-C ancestor have no class object in the image: a
// generic class keeps only a `class_ro_t` template in its generic metadata
// pattern, and a class registered through `__objc_stublist` keeps its
// `class_ro_t` in its resilient metadata pattern or in metadata the runtime
// initializes before use. Finding either takes Swift metadata, which a host
// reads; given the offsets, the functions below read such a class from its
// `class_ro_t` alone, and read a category whose class pointer is such a
// class's stub under the name the host gives the class. They assemble the
// information as `info(in:options:)` above does, and tests hold the two equal.

extension ObjCClassRODataProtocol {
    /// The `class_ro_t` at `offset`, or `nil` when no record fits there.
    ///
    /// `offset` follows the convention of ``offset``: a file offset within
    /// the slice for a standalone binary, an offset from the main cache's
    /// start for an image in a dyld shared cache.
    public init?(offset: Int, in machO: MachOFile) {
        guard offset >= 0,
              let (fileBytes, fileOffset) = machO.fileBytesAndOffset(forOffset: numericCast(offset)),
              let layout: Layout = fileBytes.read(offset: fileOffset) else {
            return nil
        }
        self.init(layout: layout, offset: offset)
    }

    /// The `class_ro_t` at `offset` bytes from `machO`'s header, or `nil`
    /// when the memory there cannot be read.
    public init?(offset: Int, in machO: MachOImage) {
        let pointer = machO.ptr.advanced(by: offset)
        guard isPointerSafelyReadable(pointer, length: MemoryLayout<Layout>.size) else {
            return nil
        }
        self.init(
            layout: pointer.assumingMemoryBound(to: Layout.self).pointee,
            offset: offset
        )
    }
}

extension ObjCClassRODataProtocol {
    /// The information of the class this `class_ro_t` describes, read from
    /// it and from `metaclassData` alone.
    ///
    /// The name and the superclass's name are used as given: a generic
    /// class's template carries no name, and nothing here points at the
    /// superclass. Class properties and class methods come from
    /// `metaclassData`, and are empty without it.
    ///
    /// An ivar whose offset slot is empty is kept, with an `offset` of 0,
    /// and named in `ivarNamesWithUnknownOffset`: the fields of a generic
    /// class lie where each specialization puts them, so its template leaves
    /// the slots for the runtime to fill. `ObjCClassProtocol.info(in:options:)`
    /// drops such an ivar.
    public func classInfo(
        name: String,
        superClassName: String?,
        metaclassData: Self?,
        in machO: MachOFile,
        options: ObjCInfoOptions = .recursive
    ) -> (info: ObjCClassInfo, ivarNamesWithUnknownOffset: Set<String>) {
        // See `ObjCClassProtocol.info(in: MachOFile)` for why this is cached.
        var _imageIndex: Int??
        func imageIndex() -> Int? {
            if let v = _imageIndex { return v }
            let v = machO.objcImageIndex
            _imageIndex = .some(v)
            return v
        }

        let protocols = resolvedProtocolLists(in: machO, imageIndex: imageIndex())
            .flatMapToExactCapacity { (m, list) in
                list.referencedProtocolInfos(
                    in: m,
                    options: options.protocolInfoOptions
                )
            }

        var ivarNamesWithUnknownOffset: Set<String> = []
        let ivars = (ivarList(in: machO)?.ivars(in: machO) ?? []).compactMapToExactCapacity { ivar -> ObjCIvarInfo? in
            if let info = ivar.info(in: machO) {
                return info
            }
            guard let name = ivar.name(in: machO),
                  let type = ivar.type(in: machO)
            else { return nil }
            ivarNamesWithUnknownOffset.insert(name)
            return .init(name: name, typeEncoding: type, offset: 0)
        }

        // Instance
        let properties = resolvedPropertyLists(in: machO, imageIndex: imageIndex())
            .flatMap { (m, list) in list.properties(in: m) }
            .compactMapToExactCapacity { $0.info(isClassProperty: false) }

        let methods = resolvedMethodLists(in: machO, imageIndex: imageIndex())
            .flatMap { (m, list) in list.methods(in: m) ?? [] }
            .compactMapToExactCapacity { $0.info(isClassMethod: false) }

        // Meta
        let classProperties = metaclassData?
            .resolvedPropertyLists(in: machO, imageIndex: imageIndex())
            .flatMap { (m, list) in list.properties(in: m) }
            .compactMapToExactCapacity { $0.info(isClassProperty: true) } ?? []

        let classMethods = metaclassData?
            .resolvedMethodLists(in: machO, imageIndex: imageIndex())
            .flatMap { (m, list) in list.methods(in: m) ?? [] }
            .compactMapToExactCapacity { $0.info(isClassMethod: true) } ?? []

        let info = ObjCClassInfo(
            name: name,
            // What `ObjCClassProtocol.version(for:)` reads off the same data.
            version: isMetaClass ? 7 : 0,
            imageName: machO.imagePath,
            instanceSize: numericCast(layout.instanceSize),
            superClassName: superClassName,
            protocols: protocols,
            ivars: ivars,
            classProperties: classProperties,
            properties: properties,
            classMethods: classMethods,
            methods: methods
        )
        return (info, ivarNamesWithUnknownOffset)
    }

    /// The information of the class this `class_ro_t` describes, read from
    /// it and from `metaclassData` alone, as the `MachOFile` counterpart
    /// reads it.
    public func classInfo(
        name: String,
        superClassName: String?,
        metaclassData: Self?,
        in machO: MachOImage,
        options: ObjCInfoOptions = .recursive
    ) -> (info: ObjCClassInfo, ivarNamesWithUnknownOffset: Set<String>) {
        // See `ObjCClassProtocol.info(in: MachOFile)` for why this is cached.
        var _imageIndex: Int??
        func imageIndex() -> Int? {
            if let v = _imageIndex { return v }
            let v = machO.objcImageIndex
            _imageIndex = .some(v)
            return v
        }

        let protocols = resolvedProtocolLists(in: machO, imageIndex: imageIndex())
            .flatMapToExactCapacity { (m, list) in
                list.referencedProtocolInfos(
                    in: m,
                    options: options.protocolInfoOptions
                )
            }

        var ivarNamesWithUnknownOffset: Set<String> = []
        let ivars = (ivarList(in: machO)?.ivars(in: machO) ?? []).compactMapToExactCapacity { ivar -> ObjCIvarInfo? in
            if let info = ivar.info(in: machO) {
                return info
            }
            guard let type = ivar.type(in: machO) else { return nil }
            let name = ivar.name(in: machO)
            ivarNamesWithUnknownOffset.insert(name)
            return .init(name: name, typeEncoding: type, offset: 0)
        }

        // Instance
        let properties = resolvedPropertyLists(in: machO, imageIndex: imageIndex())
            .flatMap { (m, list) in list.properties(in: m) }
            .compactMapToExactCapacity { $0.info(isClassProperty: false) }

        let methods = resolvedMethodLists(in: machO, imageIndex: imageIndex())
            .flatMap { (m, list) in list.methods(in: m) }
            .compactMapToExactCapacity { $0.info(isClassMethod: false) }

        // Meta
        let classProperties = metaclassData?
            .resolvedPropertyLists(in: machO, imageIndex: imageIndex())
            .flatMap { (m, list) in list.properties(in: m) }
            .compactMapToExactCapacity { $0.info(isClassProperty: true) } ?? []

        let classMethods = metaclassData?
            .resolvedMethodLists(in: machO, imageIndex: imageIndex())
            .flatMap { (m, list) in list.methods(in: m) }
            .compactMapToExactCapacity { $0.info(isClassMethod: true) } ?? []

        let info = ObjCClassInfo(
            name: name,
            // What `ObjCClassProtocol.version(for:)` reads off the same data.
            version: isMetaClass ? 7 : 0,
            imageName: machO.path,
            instanceSize: numericCast(layout.instanceSize),
            superClassName: superClassName,
            protocols: protocols,
            ivars: ivars,
            classProperties: classProperties,
            properties: properties,
            classMethods: classMethods,
            methods: methods
        )
        return (info, ivarNamesWithUnknownOffset)
    }
}

extension ObjCCategoryProtocol {
    /// The information of this category, attributed to the class named
    /// `className` rather than to a name read off its class pointer.
    ///
    /// Swift points a category of a class whose superclass lives in another
    /// module built for library evolution at the class's stub, which records
    /// no name: `className(in:)` then falls back on a local symbol, and a
    /// stripped image has none, so `info(in:options:)` returns `nil`. Given
    /// the name of the class whose stub it is, the category reads all the
    /// same.
    public func info(
        in machO: MachOFile,
        className: String,
        options: ObjCInfoOptions = .recursive
    ) -> ObjCCategoryInfo? {
        guard let name = name(in: machO) else {
            return nil
        }

        let protocols = protocolList(in: machO)?
            .referencedProtocolInfos(
                in: machO,
                options: options.protocolInfoOptions
            ) ?? []

        // Instance
        let propertiesList = instancePropertyList(in: machO)
        let properties = propertiesList?
            .properties(in: machO)
            .compactMapToExactCapacity { $0.info(isClassProperty: false) } ?? []

        let methodsList = instanceMethodList(in: machO)
        let methods = methodsList?
            .methods(in: machO)?
            .compactMapToExactCapacity { $0.info(isClassMethod: false) } ?? []

        // Meta
        let classPropertiesList = classPropertyList(in: machO)
        let classProperties = classPropertiesList?
            .properties(in: machO)
            .compactMapToExactCapacity { $0.info(isClassProperty: true) } ?? []

        let classMethodsList = classMethodList(in: machO)
        let classMethods = classMethodsList?
            .methods(in: machO)?
            .compactMapToExactCapacity { $0.info(isClassMethod: true) } ?? []

        return .init(
            name: name,
            className: className,
            protocols: protocols,
            classProperties: classProperties,
            properties: properties,
            classMethods: classMethods,
            methods: methods
        )
    }

    /// The information of this category, attributed to the class named
    /// `className`, as the `MachOFile` counterpart reads it.
    public func info(
        in machO: MachOImage,
        className: String,
        options: ObjCInfoOptions = .recursive
    ) -> ObjCCategoryInfo? {
        guard let name = name(in: machO) else {
            return nil
        }

        let protocols = protocolList(in: machO)?
            .referencedProtocolInfos(
                in: machO,
                options: options.protocolInfoOptions
            ) ?? []

        // Instance
        let propertiesList = instancePropertyList(in: machO)
        let properties = propertiesList?
            .properties(in: machO)
            .compactMapToExactCapacity { $0.info(isClassProperty: false) } ?? []

        let methodsList = instanceMethodList(in: machO)
        let methods = methodsList?
            .methods(in: machO)
            .compactMapToExactCapacity { $0.info(isClassMethod: false) } ?? []

        // Meta
        let classPropertiesList = classPropertyList(in: machO)
        let classProperties = classPropertiesList?
            .properties(in: machO)
            .compactMapToExactCapacity { $0.info(isClassProperty: true) } ?? []

        let classMethodsList = classMethodList(in: machO)
        let classMethods = classMethodsList?
            .methods(in: machO)
            .compactMapToExactCapacity { $0.info(isClassMethod: true) } ?? []

        return .init(
            name: name,
            className: className,
            protocols: protocols,
            classProperties: classProperties,
            properties: properties,
            classMethods: classMethods,
            methods: methods
        )
    }
}

// MARK: - Ivar Offset Variables
//
// Added by this fork for the exported declarations proposal, and kept to the
// end of the file like the block above. An ivar record's offset pointer
// points at the variable the runtime keeps the ivar's offset in, and that
// variable is what a linker symbol publishes: `_OBJC_IVAR_$_<class>.<ivar>`
// from clang, the field offset `$s…Wvd` from Swift. Whether it is exported
// is a question about where it is, which `offset(in:)` reads through and
// drops; the functions below keep it.

extension ObjCClassProtocol {
    /// Where each ivar of this class keeps its offset: the offset of the
    /// variable its record's offset pointer points at, by ivar name.
    ///
    /// Offsets follow the convention of ``offset``: a file offset within the
    /// slice for a standalone binary, an offset from the main cache's start
    /// for an image in a dyld shared cache. An ivar whose pointer resolves to
    /// nothing is absent, as it is from `info(in:options:)`, which drops an
    /// ivar it cannot read the offset of.
    public func ivarOffsetVariableOffsets(in machO: MachOFile) -> [String: Int] {
        guard let ivars = classROData(in: machO)?.ivarList(in: machO)?.ivars(in: machO) else { return [:] }
        var offsetVariableOffsetByIvarName: [String: Int] = [:]
        for ivar in ivars {
            // Resolved as `offset(in:)` resolves it, the bind to the image's
            // own export an `-interposable` dylib points an exported ivar's
            // offset with included.
            guard let name = ivar.name(in: machO),
                  let resolved = machO.resolveRebase(ivar.unresolvedValue(of: .offset))
            else { continue }
            offsetVariableOffsetByIvarName[name] = Int(resolved.offset)
        }
        return offsetVariableOffsetByIvarName
    }

    /// Where each ivar of this class keeps its offset: the offset of the
    /// variable its record's offset pointer points at from `machO`'s header,
    /// by ivar name. An ivar whose pointer is null is absent, as it is from
    /// `info(in:options:)`.
    public func ivarOffsetVariableOffsets(in machO: MachOImage) -> [String: Int] {
        guard let ivars = data(in: machO)?.data.ivarList(in: machO)?.ivars(in: machO) else { return [:] }
        var offsetVariableOffsetByIvarName: [String: Int] = [:]
        for ivar in ivars where ivar.layout.offset != 0 {
            let offsetVariableAddress = machO.stripPointerTags(of: numericCast(ivar.layout.offset))
            offsetVariableOffsetByIvarName[ivar.name(in: machO)] = Int(offsetVariableAddress) - Int(bitPattern: machO.ptr)
        }
        return offsetVariableOffsetByIvarName
    }
}

// MARK: - Arrays Allocated for Their Elements
//
// Added by this fork for the proposal on slimming the indexes. The member
// arrays above were built by `compactMap` and `flatMap`, which append one
// element at a time and leave the doubling's slack behind: on average 1.4
// times the elements' memory, kept for as long as the info lives. These build
// the same elements, in the same order, into an array allocated for them.

extension Collection {
    /// `compactMap(_:)` into an array whose capacity is what a fresh array of
    /// its elements has: room for every element is set aside first, and when
    /// `transform` drops some, the result is copied into a fitting array.
    fileprivate func compactMapToExactCapacity<ElementOfResult>(
        _ transform: (Element) throws -> ElementOfResult?
    ) rethrows -> [ElementOfResult] {
        let elementCount = count
        var result: [ElementOfResult] = []
        result.reserveCapacity(elementCount)
        for element in self {
            if let transformedElement = try transform(element) {
                result.append(transformedElement)
            }
        }
        return result.count == elementCount ? result : result.fittedToCount()
    }

    /// `flatMap(_:)` into an array whose capacity is what a fresh array of
    /// its elements has, when every segment `transform` gives is one: a
    /// single array segment is returned as it is.
    fileprivate func flatMapToExactCapacity<Segment: Collection>(
        _ transform: (Element) throws -> Segment
    ) rethrows -> [Segment.Element] {
        let segments = try map(transform)
        if segments.count == 1, let onlySegment = segments[segments.startIndex] as? [Segment.Element] {
            return onlySegment
        }
        var result: [Segment.Element] = []
        result.reserveCapacity(segments.reduce(0) { $0 + $1.count })
        for segment in segments {
            result.append(contentsOf: segment)
        }
        return result
    }
}

extension Array {
    /// A copy in an array allocated for exactly the elements.
    fileprivate func fittedToCount() -> [Element] {
        guard !isEmpty else { return [] }
        return [Element](unsafeUninitializedCapacity: count) { buffer, initializedCount in
            initializedCount = buffer.initialize(fromContentsOf: self)
        }
    }
}
