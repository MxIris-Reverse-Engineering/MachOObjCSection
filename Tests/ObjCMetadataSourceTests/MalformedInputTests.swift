import Testing
import Foundation
import MachOKit
import ObjCDump
@testable import MachOObjCSection
@testable import ObjCIndexing

/// A damaged binary reads as less than an intact one — an empty list, a
/// missing name, a shorter superclass chain — and never stops the process or
/// hangs it. MachOSwiftSection reads every binary of a system in one process,
/// and one damaged file must not end the run for all the others.
///
/// The damage is done to a dylib compiled for the test (`MalformedFixture`),
/// and each crash is caught in a child process (`processExitsWith:`), so a
/// regression fails the one test instead of ending the suite.
@Suite("Damaged binaries")
struct MalformedInputTests {
    // MARK: - Damage

    /// `MalformedChild`'s superclass slot pointing back at `MalformedChild`.
    static func superclassLoop(_ bytes: inout Data, _ machO: MachOFile) throws {
        let child = try MalformedFixture.objCClass(named: "MalformedChild", in: machO)
        let childAddress = try MalformedFixture.address(ofFileOffset: child.offset, in: machO)
        // class_t: isa, then superclass.
        MalformedFixture.write(childAddress, at: child.offset + 8, in: &bytes)
    }

    /// `MalformedChild`'s method list claiming far more entries than the file
    /// holds.
    static func overlongMethodList(_ bytes: inout Data, _ machO: MachOFile) throws {
        let child = try MalformedFixture.objCClass(named: "MalformedChild", in: machO)
        let readOnlyData = try #require(child.classROData(in: machO))
        let methodList = try #require(readOnlyData.methodList(in: machO))
        // method_list_t: entsizeAndFlags, then count.
        MalformedFixture.write(UInt32(0x00FF_FFFF), at: methodList.offset + 4, in: &bytes)
    }

    /// The `__objc_methlist` section claiming far more bytes than the file
    /// holds.
    static func overlongMethodListSection(_ bytes: inout Data, _ machO: MachOFile) throws {
        // section_64: sectname[16], segname[16], addr, then size.
        let sectionHeader = try MalformedFixture.loadCommandNameOffset("__objc_methlist", in: bytes)
        MalformedFixture.write(UInt64(0x1000_0000), at: sectionHeader + 40, in: &bytes)
    }

    /// The first list in `__objc_methlist` claiming to be a list of pointer
    /// entries, whose entries are twice the size of the relative ones it holds.
    static func mismatchedMethodListEntrySize(_ bytes: inout Data, _ machO: MachOFile) throws {
        let section = try #require(machO.sections64.first { $0.sectionName == "__objc_methlist" }, "the fixture has no __objc_methlist")
        let entrySizeAndFlags = MalformedFixture.read(UInt32.self, at: section.offset, in: bytes)
        // Keep the relative entry size, drop the flag that says relative.
        MalformedFixture.write(entrySizeAndFlags & 0x0000_FFFC, at: section.offset, in: &bytes)
    }

    /// `MalformedChild`'s name pointing 32 MB past the end of the file, inside
    /// a `__LINKEDIT` that claims 64 MB more than the file holds.
    static func nameBeyondTheFile(_ bytes: inout Data, _ machO: MachOFile) throws {
        // segment_command_64: cmd, cmdsize, segname[16], vmaddr, vmsize, fileoff, filesize.
        let segmentCommand = try MalformedFixture.loadCommandNameOffset("__LINKEDIT", in: bytes) - 8
        let virtualMemoryAddress = MalformedFixture.read(UInt64.self, at: segmentCommand + 24, in: bytes)
        let virtualMemorySize = MalformedFixture.read(UInt64.self, at: segmentCommand + 32, in: bytes)
        let fileSize = MalformedFixture.read(UInt64.self, at: segmentCommand + 48, in: bytes)
        let extraSize: UInt64 = 64 << 20
        MalformedFixture.write(virtualMemorySize + extraSize, at: segmentCommand + 32, in: &bytes)
        MalformedFixture.write(fileSize + extraSize, at: segmentCommand + 48, in: &bytes)

        let child = try MalformedFixture.objCClass(named: "MalformedChild", in: machO)
        let readOnlyData = try #require(child.classROData(in: machO))
        // class_ro_t: flags, instanceStart, instanceSize, reserved, ivarLayout, then name.
        MalformedFixture.write(virtualMemoryAddress + fileSize + extraSize / 2, at: readOnlyData.offset + 24, in: &bytes)
    }

    // MARK: - Premises

    @Test("The intact fixture reads whole")
    func intactFixtureReadsWhole() throws {
        let machO = try MalformedFixture.intactMachOFile()
        let child = try MalformedFixture.objCClass(named: "MalformedChild", in: machO)
        let readOnlyData = try #require(child.classROData(in: machO))
        let methods = try #require(readOnlyData.methodList(in: machO)?.methods(in: machO))
        #expect(methods.map(\.name).sorted() == ["firstMethod", "secondMethod", "setValue:", "value"])
        let (_, superclass) = try #require(child.superClass(in: machO))
        #expect(superclass.classROData(in: machO)?.name(in: machO) == "MalformedBase")
        #expect(try #require(machO.objc.methods).contains { _ in true })
    }

    @Test("The damaged name points past the end of the file")
    func damagedNamePointsPastTheFile() throws {
        let machO = try MalformedFixture.machOFile(damagedBy: Self.nameBeyondTheFile)
        let child = try #require(machO.objc.classes64?.first { $0.classROData(in: machO)?.name(in: machO) != "MalformedBase" })
        let readOnlyData = try #require(child.classROData(in: machO))
        let resolved = try #require(machO.resolveRebase(readOnlyData.unresolvedValue(of: .name)))
        let fileSize = try #require(try FileManager.default.attributesOfItem(atPath: machO.url.path)[.size] as? Int)
        #expect(resolved.offset > fileSize)
    }

    // MARK: - Hangs

    @Test("A superclass chain that loops back on itself ends")
    func superclassLoopEnds() async {
        await #expect(processExitsWith: .success) {
            let machO = try MalformedFixture.machOFile(damagedBy: MalformedInputTests.superclassLoop)
            // A loop runs until this ends the process; the indexing itself
            // takes milliseconds.
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) { exit(124) }
            let indexer = ObjCInterfaceIndexer(machO: machO, imagePath: machO.imagePath)
            try await indexer.prepare()
        }
    }

    @Test("A superclass chain that loops back on itself lists each class once")
    func superclassLoopListsEachClassOnce() async throws {
        let machO = try MalformedFixture.machOFile(damagedBy: Self.superclassLoop)
        let indexer = ObjCInterfaceIndexer(machO: machO, imagePath: machO.imagePath)
        try await indexer.prepare()
        let chain = try #require(indexer.classInfoChain(forName: "MalformedChild"))
        #expect(chain.map(\.name) == ["MalformedChild"])
        #expect(indexer.superclassNames(ofClassNamed: "MalformedChild") == ["MalformedChild"])
    }

    // MARK: - Crashes

    @Test("A method list longer than the file reads as no methods")
    func overlongMethodListReadsAsNoMethods() async {
        await #expect(processExitsWith: .success) {
            let machO = try MalformedFixture.machOFile(damagedBy: MalformedInputTests.overlongMethodList)
            let child = try MalformedFixture.objCClass(named: "MalformedChild", in: machO)
            let methods = child.classROData(in: machO)?.methodList(in: machO)?.methods(in: machO) ?? []
            guard methods.isEmpty else { exit(2) }
        }
    }

    @Test("A method list section longer than the file reads as no method lists")
    func overlongMethodListSectionReadsAsNothing() async {
        await #expect(processExitsWith: .success) {
            let machO = try MalformedFixture.machOFile(damagedBy: MalformedInputTests.overlongMethodListSection)
            guard machO.objc.methods == nil else { exit(2) }
        }
    }

    @Test("A method list whose entry size does not fit its kind ends the walk over the section")
    func mismatchedEntrySizeEndsTheWalk() async {
        await #expect(processExitsWith: .success) {
            let machO = try MalformedFixture.machOFile(damagedBy: MalformedInputTests.mismatchedMethodListEntrySize)
            let methodLists = try #require(machO.objc.methods)
            guard Array(methodLists).isEmpty else { exit(2) }
        }
    }

    @Test("A name past the end of the file reads as no name")
    func nameBeyondTheFileReadsAsNoName() async {
        await #expect(processExitsWith: .success) {
            let machO = try MalformedFixture.machOFile(damagedBy: MalformedInputTests.nameBeyondTheFile)
            let classes = try #require(machO.objc.classes64)
            let names = classes.map { $0.classROData(in: machO)?.name(in: machO) }
            // The damaged name reads as none, not as whatever lies past the
            // mapping; the other class reads as before.
            guard names.contains(nil) else { exit(2) }
            guard names.contains("MalformedBase") else { exit(3) }
        }
    }
}
