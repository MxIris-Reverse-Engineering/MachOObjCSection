import Testing
import Foundation
import MachOKit
import MachOKitExtensions
@testable import MachOObjCSection
@testable import ObjCIndexing

/// Reading Objective-C metadata opens no file of its own: every byte comes out
/// of the mapping MachOKit made when it opened the file or the dyld cache.
///
/// This module used to map every file it read a second time, one descriptor
/// per file — per sub-cache file for an image of a dyld cache, 80-odd of them
/// on macOS 27 — and opened each mapping with `try!`. Reading AVKit and the
/// images it links out of the host's cache under the default limit of 256
/// descriptors ran out of them and stopped the process (`system error 24`).
///
/// Each test reads in a child process (`processExitsWith:`): the descriptor
/// count is the whole process's, which suites running beside it would change,
/// and the limit it lowers would starve them. A child that still opens a
/// descriptor exits with 10 plus the number it opened.
@Suite("Reading opens no file of its own")
struct SharedFileMappingTests {
    /// Images of the host's dyld cache that stopped `swift-section interface`
    /// when read with their dependencies under the default descriptor limit.
    static let cacheImagePaths: [String] = [
        "/System/Library/Frameworks/AVKit.framework/Versions/A/AVKit",
        "/System/Library/Frameworks/ContactsUI.framework/Versions/A/ContactsUI",
        "/System/Library/Frameworks/ExtensionKit.framework/Versions/A/ExtensionKit",
        "/System/Library/Frameworks/GameSave.framework/Versions/A/GameSave",
        "/System/Library/Frameworks/ImagePlayground.framework/Versions/A/ImagePlayground",
        "/System/Library/Frameworks/ImmersiveMediaSupport.framework/Versions/A/ImmersiveMediaSupport",
        "/System/Library/Frameworks/SharedWithYou.framework/Versions/A/SharedWithYou",
        "/System/Library/Frameworks/StickerKit.framework/Versions/A/StickerKit",
        "/System/Library/Frameworks/SuggestedActions.framework/Versions/A/SuggestedActions",
        "/System/Library/Frameworks/PaperKit.framework/Versions/A/PaperKit",
    ]

    /// Room left above the descriptors open before the read: whatever MachOKit
    /// opens for a moment while it looks a value up, never one per file read.
    static let descriptorHeadroom: rlim_t = 16

    static func openDescriptorCount() -> Int {
        // The listing's own descriptor is counted every time alike.
        (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? -1
    }

    /// Lowers the soft descriptor limit to what is open now plus
    /// ``descriptorHeadroom``, and answers what is open now.
    static func limitDescriptorsToWhatIsOpen() -> Int {
        let openCount = openDescriptorCount()
        var limit = rlimit()
        guard openCount >= 0, getrlimit(RLIMIT_NOFILE, &limit) == 0 else { exit(3) }
        limit.rlim_cur = rlim_t(openCount) + descriptorHeadroom
        guard setrlimit(RLIMIT_NOFILE, &limit) == 0 else { exit(3) }
        return openCount
    }

    static func exitIfDescriptorsWereOpened(since openCount: Int) {
        let openedCount = openDescriptorCount() - openCount
        if openedCount != 0 {
            exit(Int32(clamping: 10 + min(max(openedCount, -9), 100)))
        }
    }

    static func indexEveryCacheImage() async throws {
        guard let hostCache = FullDyldCache.cachedHost else { exit(4) }
        let images = cacheImagePaths.compactMap { hostCache.machOFile(by: .path($0)) }
        guard !images.isEmpty else { exit(4) }

        let openCount = limitDescriptorsToWhatIsOpen()
        for image in images {
            let indexer = ObjCInterfaceIndexer(machO: image, imagePath: image.imagePath)
            try await indexer.prepare()
        }
        exitIfDescriptorsWereOpened(since: openCount)
    }

    static func indexStandaloneFile() async throws {
        guard let url = Bundle.module.url(forResource: "libObjCSection64BitFixture", withExtension: "dylib"),
              case .machO(let machO) = try MachOKit.loadFromFile(url: url) else {
            exit(4)
        }

        let openCount = limitDescriptorsToWhatIsOpen()
        let indexer = ObjCInterfaceIndexer(machO: machO, imagePath: machO.imagePath)
        try await indexer.prepare()
        exitIfDescriptorsWereOpened(since: openCount)
    }

    @Test(
        "Reading images of the host's dyld cache opens no descriptor",
        .enabled(if: FullDyldCache.cachedHost != nil)
    )
    func cacheImagesOpenNoDescriptor() async {
        await #expect(processExitsWith: .success) {
            try await SharedFileMappingTests.indexEveryCacheImage()
        }
    }

    @Test("Reading a standalone file opens no descriptor")
    func standaloneFileOpensNoDescriptor() async {
        await #expect(processExitsWith: .success) {
            try await SharedFileMappingTests.indexStandaloneFile()
        }
    }
}
