import Testing
import Foundation
@_spi(Support) import MachOKit
internal import MachOKitExtensions
@testable import MachOObjCSection

/// What the per-file lookup of a dyld cache keeps — the image an address lies
/// in, the image an Objective-C header index names — hangs off the file's
/// handle and has to go away with it. A lookup that kept a `MachOFile` or a
/// `DyldCache` kept the handle it hangs off, so every cache a process had read
/// an address or a header index out of stayed open, with thousands of images,
/// for the rest of the process.
@Suite("Lifetime of a dyld cache's image lookup", .enabled(if: DyldCache.host != nil, "needs the running system's dyld cache"))
struct DyldCacheImageLookupLifetimeTests {
    /// Foundation in the running system's cache, and the address of its Mach-O
    /// header, which only Foundation's `__TEXT` contains. The image's `cache`
    /// is the file of the cache its header lies in, which is where an address
    /// lookup finds it: `machO(containing:)` answers for the images of one file.
    private static func foundation() throws -> (image: MachOFile, headerAddress: UInt64) {
        let cache = try DyldCache(url: try #require(DyldCache.host?.url))
        let foundation = try #require(cache.machOFile(by: .name("Foundation")))
        let text = try #require(foundation.segments64.first { $0.segmentName == "__TEXT" })
        return (foundation, UInt64(text.virtualMemoryAddress))
    }

    @Test("A cache nobody looked anything up in goes away")
    func untouchedCacheGoesAway() throws {
        weak var weakImageCache: DyldCache?
        weak var weakMainCache: DyldCache?
        try autoreleasepool {
            let (foundation, _) = try Self.foundation()
            let imageCache = try #require(foundation.cache)
            weakImageCache = imageCache
            weakMainCache = imageCache.mainCache
        }
        #expect(weakImageCache == nil, "the premise: nothing else keeps the cache file")
        #expect(weakMainCache == nil, "the premise: nothing else keeps the main cache")
    }

    @Test("A cache an address was looked up in goes away")
    func cacheWithAddressLookupGoesAway() throws {
        weak var weakImageCache: DyldCache?
        weak var weakMainCache: DyldCache?
        try autoreleasepool {
            let (foundation, headerAddress) = try Self.foundation()
            let imageCache = try #require(foundation.cache)
            weakImageCache = imageCache
            weakMainCache = imageCache.mainCache
            #expect(imageCache.machO(containing: headerAddress)?.imagePath == foundation.imagePath)
        }
        #expect(weakImageCache == nil)
        #expect(weakMainCache == nil)
    }

    @Test("A cache a header index was looked up in goes away")
    func cacheWithHeaderIndexLookupGoesAway() throws {
        weak var weakCache: DyldCache?
        try autoreleasepool {
            let cache = try DyldCache(url: try #require(DyldCache.host?.url))
            weakCache = cache
            #expect(cache._machO(at: 0) != nil)
        }
        #expect(weakCache == nil)
    }

    @Test("Looking an address up twice answers the same image")
    func repeatedAddressLookupAnswersTheSameImage() throws {
        let (foundation, headerAddress) = try Self.foundation()
        let imageCache = try #require(foundation.cache)

        let first = try #require(imageCache.machO(containing: headerAddress))
        let second = try #require(imageCache.machO(containing: headerAddress))

        #expect(first.imagePath == foundation.imagePath)
        #expect(second.imagePath == foundation.imagePath)
        #expect(first.headerStartOffsetInCache == foundation.headerStartOffsetInCache)
        #expect(second.headerStartOffsetInCache == foundation.headerStartOffsetInCache)
    }

    @Test("Looking a header index up twice answers the same image in the same file")
    func repeatedHeaderIndexLookupAnswersTheSameImage() throws {
        let cache = try DyldCache(url: try #require(DyldCache.host?.url))

        let first = try #require(cache._machO(at: 0))
        let second = try #require(cache._machO(at: 0))

        #expect(first.value.imagePath == second.value.imagePath)
        #expect(first.value.headerStartOffsetInCache == second.value.headerStartOffsetInCache)
        #expect(first.cache.url == second.cache.url)
    }
}
