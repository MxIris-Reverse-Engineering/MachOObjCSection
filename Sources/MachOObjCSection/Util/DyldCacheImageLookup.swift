//
//  DyldCacheImageLookup.swift
//  MachOObjCSection
//

import Foundation
@_spi(Support) import MachOKit

/// What one opening of a dyld cache file answers about its images, each
/// answer worked out once: the image an address lies in, and the image an
/// Objective-C header index names.
///
/// It hangs off the opening's file handle identity, which every `DyldCache`
/// MachOKit assembles for the file shares, and goes away with it. So it keeps
/// only values: a `MachOFile` or a `DyldCache` of this cache holds the handle,
/// and kept here it would keep the handle — and with it this lookup, its
/// thousands of images and the file's mapping — for the rest of the process.
/// The images it answers with are built from those values on each request,
/// which reads one Mach-O header.
final class DyldCacheImageLookup: @unchecked Sendable {
    private static let lookups = OwnerAttachedValues<any FileHandleIdentity & AnyObject, DyldCacheImageLookup>()

    /// An image of a dyld cache file: as much as building its `MachOFile`
    /// takes, given the file.
    struct CacheImage: Sendable {
        let imagePath: String
        let headerStartOffsetInCache: Int

        init(_ machO: MachOFile) {
            self.imagePath = machO.imagePath
            self.headerStartOffsetInCache = machO.headerStartOffsetInCache
        }

        func machO(in cache: DyldCache) -> MachOFile? {
            try? MachOFile(
                url: cache.url,
                imagePath: imagePath,
                headerStartOffsetInCache: headerStartOffsetInCache,
                cache: cache
            )
        }
    }

    /// The image an Objective-C header index names, and the file of the cache
    /// its header lies in — which need not be the file that asks.
    struct IndexedImage: Sendable {
        let cacheFilePath: String
        let image: CacheImage
    }

    /// The cache's Objective-C header infos by index, read once: the header
    /// optimization lives in one of the cache's files, and finding it walks
    /// them all.
    struct ObjCHeaderInfos {
        let headerOptimizationRO64: ObjCHeaderOptimizationRO64?
        let headerInfos64ByIndex: [Int: ObjCHeaderInfoRO64]
        let headerOptimizationRO32: ObjCHeaderOptimizationRO32?
        let headerInfos32ByIndex: [Int: ObjCHeaderInfoRO32]
    }

    private let lock = NSLock()
    private var addressTable: CacheImageAddressTable<CacheImage>?
    private var objcHeaderInfos: ObjCHeaderInfos?
    private var indexedImagesByHeaderIndex: [Int: IndexedImage?] = [:]
    /// The other files of the cache that header-index answers lie in, each
    /// opened once. Opened from the file and the main cache's header alone,
    /// each holds a handle of its own and nothing of the file this lookup
    /// hangs off, so keeping them here keeps nothing that keeps the lookup.
    private var subCachesByPath: [String: DyldCache] = [:]

    private init() {}

    static func lookup(for cache: DyldCache) -> DyldCacheImageLookup {
        lookups.value(for: cache.fileHandleIdentity) { DyldCacheImageLookup() }
    }

    /// The first of `cache.machOFiles()` one of whose segments contains
    /// `unslidAddress`.
    func machO(containing unslidAddress: UInt64, in cache: DyldCache) -> MachOFile? {
        addressTable(of: cache).image(containing: unslidAddress)?.machO(in: cache)
    }

    /// The image the Objective-C header at `index` names, as `locate` finds
    /// it the first time it is asked for. Located outside the lock — locating
    /// opens sub-cache files — and the first finished answer is kept.
    func locatedImage(
        atHeaderIndex index: Int,
        askedBy cache: DyldCache,
        locating locate: () -> DyldCache.LocatedValue<MachOFile>?
    ) -> DyldCache.LocatedValue<MachOFile>? {
        if case let .some(indexedImage) = lock.withLock({ indexedImagesByHeaderIndex[index] }) {
            return indexedImage.flatMap { locatedImage($0, askedBy: cache) }
        }
        let locatedImage = locate()
        let indexedImage = locatedImage.map {
            IndexedImage(cacheFilePath: $0.cache.url.path, image: CacheImage($0.value))
        }
        lock.withLock {
            if indexedImagesByHeaderIndex.index(forKey: index) == nil {
                indexedImagesByHeaderIndex[index] = .some(indexedImage)
            }
        }
        return locatedImage
    }

    /// The cache's Objective-C header infos, read the first time they are
    /// asked for. The first header listed under an index answers for it, as
    /// the search over the list did.
    func objcHeaderInfos(of cache: DyldCache) -> ObjCHeaderInfos {
        if let objcHeaderInfos = lock.withLock({ objcHeaderInfos }) {
            return objcHeaderInfos
        }
        let headerOptimizationRO64 = cache._headerOptimizationRO64
        let headerOptimizationRO32 = cache._headerOptimizationRO32
        let builtHeaderInfos = ObjCHeaderInfos(
            headerOptimizationRO64: headerOptimizationRO64?.value,
            headerInfos64ByIndex: Self.headerInfosByIndex(headerOptimizationRO64.flatMap { $0.value.headerInfos(in: $0.cache) }),
            headerOptimizationRO32: headerOptimizationRO32?.value,
            headerInfos32ByIndex: Self.headerInfosByIndex(headerOptimizationRO32.flatMap { $0.value.headerInfos(in: $0.cache) })
        )
        return lock.withLock {
            if let objcHeaderInfos {
                return objcHeaderInfos
            }
            objcHeaderInfos = builtHeaderInfos
            return builtHeaderInfos
        }
    }

    private static func headerInfosByIndex<HeaderInfo: ObjCHeaderInfoROProtocol>(
        _ headerInfos: AnyRandomAccessCollection<HeaderInfo>?
    ) -> [Int: HeaderInfo] {
        guard let headerInfos else { return [:] }
        var headerInfosByIndex: [Int: HeaderInfo] = [:]
        for headerInfo in headerInfos where headerInfosByIndex[headerInfo.index] == nil {
            headerInfosByIndex[headerInfo.index] = headerInfo
        }
        return headerInfosByIndex
    }

    private func addressTable(of cache: DyldCache) -> CacheImageAddressTable<CacheImage> {
        if let addressTable = lock.withLock({ addressTable }) {
            return addressTable
        }
        let builtTable = CacheImageAddressTable(images: cache.machOFiles()) { machO in
            machO.is64Bit
                ? machO.segments64.compactMap(\.virtualMemoryRange)
                : machO.segments32.compactMap(\.virtualMemoryRange)
        }
        .mapImages(CacheImage.init)
        return lock.withLock {
            if let addressTable {
                return addressTable
            }
            addressTable = builtTable
            return builtTable
        }
    }

    /// `indexedImage` built in the file of the cache it lies in: the asking
    /// file, the main cache, or another file of the cache.
    private func locatedImage(_ indexedImage: IndexedImage, askedBy cache: DyldCache) -> DyldCache.LocatedValue<MachOFile>? {
        let imageCache: DyldCache
        if indexedImage.cacheFilePath == cache.url.path {
            imageCache = cache
        } else if let mainCache = cache.mainCache, indexedImage.cacheFilePath == mainCache.url.path {
            imageCache = mainCache
        } else if let subCache = subCache(atPath: indexedImage.cacheFilePath, mainCacheHeader: cache.mainCacheHeader) {
            imageCache = subCache
        } else {
            return nil
        }
        guard let machO = indexedImage.image.machO(in: imageCache) else { return nil }
        return DyldCache.LocatedValue(cache: imageCache, value: machO)
    }

    private func subCache(atPath path: String, mainCacheHeader: DyldCacheHeader) -> DyldCache? {
        if let subCache = lock.withLock({ subCachesByPath[path] }) {
            return subCache
        }
        guard let openedSubCache = try? DyldCache(
            subcacheUrl: URL(fileURLWithPath: path),
            mainCacheHeader: mainCacheHeader
        ) else {
            return nil
        }
        return lock.withLock {
            if let subCache = subCachesByPath[path] {
                return subCache
            }
            subCachesByPath[path] = openedSubCache
            return openedSubCache
        }
    }
}
