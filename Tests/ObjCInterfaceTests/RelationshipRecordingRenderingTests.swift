import Testing
import Foundation
import MachOKit
import ObjCIndexing
import ObjCInterface
import ObjCMetadataSource
import Semantic
internal import MachOKitExtensions

/// Recording relationships only adds a table to the index: everything the
/// index lists and prints stays the same.
@Suite("Rendering while recording relationships")
struct RelationshipRecordingRenderingTests {
    /// Read from the file, whose bytes no runtime rewrites between the two
    /// readings.
    @Test("The interface is the same with and without the relationship table")
    func interfaceDoesNotDependOnRecording() async throws {
        let cacheURL = try #require(DyldCache.host?.url)
        let machO = try #require(try DyldCache(url: cacheURL).machOFile(by: .name("CoreData")), "no CoreData in the dyld cache file")
        let plainInterface = try await Self.interface(of: machO, recordsRelationships: false)
        let recordingInterface = try await Self.interface(of: machO, recordsRelationships: true)

        #expect(plainInterface.count > 100)
        #expect(Set(plainInterface.keys) == Set(recordingInterface.keys))
        let differingNames = plainInterface.filter { recordingInterface[$0.key] != $0.value }.keys.sorted()
        #expect(differingNames.isEmpty, "\(differingNames.count) of \(plainInterface.count) differ: \(differingNames.prefix(10))")
    }

    /// Every declaration the index prints, by its kind and name.
    private static func interface(of machO: MachOFile, recordsRelationships: Bool) async throws -> [String: String?] {
        let indexer = ObjCInterfaceIndexer(machO: machO, imagePath: machO.imagePath, recordsRelationships: recordsRelationships)
        try await indexer.prepare()
        #expect((indexer.relationshipTable != nil) == recordsRelationships)

        let builder = ObjCInterfaceBuilder(indexer: indexer, machO: machO)
        var interface: [String: String?] = [:]
        for name in indexer.classNames {
            interface["class \(name)"] = .some(builder.classInterface(named: name)?.string)
        }
        for name in indexer.protocolNames {
            interface["protocol \(name)"] = .some(builder.protocolInterface(named: name)?.string)
        }
        for name in indexer.categoryNames {
            interface["category \(name)"] = .some(builder.categoryInterface(uniqueName: name)?.string)
        }
        for name in indexer.structNames {
            interface["struct \(name)"] = .some(builder.structInterface(named: name)?.string)
        }
        for name in indexer.unionNames {
            interface["union \(name)"] = .some(builder.unionInterface(named: name)?.string)
        }
        return interface
    }
}
