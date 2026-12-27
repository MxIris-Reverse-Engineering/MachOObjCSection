import Testing
import Foundation
import MachOKit
import ObjCDump
@testable import MachOObjCSection
@testable import ObjCIndexing
import ObjCMetadataSource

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

    /// Where a pointer lies in `class_ro_t`: after flags, instanceStart,
    /// instanceSize, reserved, ivarLayout and name.
    enum ListSlot {
        static let methods = 32
        static let protocols = 40
        static let properties = 64
    }

    /// The pointer at `slot` of `MalformedChild`'s read-only data leading to a
    /// list of lists whose one entry says that its list starts before the
    /// file. It is written over the child's method list.
    static func listBeforeTheFile(from slot: Int, _ bytes: inout Data, _ machO: MachOFile) throws {
        let child = try MalformedFixture.objCClass(named: "MalformedChild", in: machO)
        let readOnlyData = try #require(child.classROData(in: machO))
        let methodList = try #require(readOnlyData.methodList(in: machO))
        // relative_list_list_t: the size of an entry and how many, then each
        // entry's image index in 16 bits and offset from the entry in 48.
        MalformedFixture.write(UInt32(8), at: methodList.offset, in: &bytes)
        MalformedFixture.write(UInt32(1), at: methodList.offset + 4, in: &bytes)
        let listOffset = -Int64(methodList.offset) - 0x1000
        MalformedFixture.write(listOffset << 16, at: methodList.offset + 8, in: &bytes)
        // The low bit of the pointer says that it leads to a list of lists.
        let address = try MalformedFixture.address(ofFileOffset: methodList.offset, in: machO)
        MalformedFixture.write(address | 1, at: readOnlyData.offset + slot, in: &bytes)
    }

    /// `MalformedChild` adopting more protocols than an `Int` counts.
    static func uncountableProtocolList(_ bytes: inout Data, _ machO: MachOFile) throws {
        let child = try MalformedFixture.objCClass(named: "MalformedChild", in: machO)
        let readOnlyData = try #require(child.classROData(in: machO))
        let methodList = try #require(readOnlyData.methodList(in: machO))
        // protocol_list_t: a count as wide as a pointer.
        MalformedFixture.write(UInt64.max, at: methodList.offset, in: &bytes)
        let address = try MalformedFixture.address(ofFileOffset: methodList.offset, in: machO)
        MalformedFixture.write(address, at: readOnlyData.offset + ListSlot.protocols, in: &bytes)
    }

    /// One 64-bit field of a segment command or section header overwritten.
    /// Both keep a fixed 16-byte name; `distance` counts from it.
    static func headerField(
        of name: String,
        at distance: Int,
        value: UInt64
    ) -> (inout Data, MachOFile) throws -> Void {
        { bytes, _ in
            let nameOffset = try MalformedFixture.loadCommandNameOffset(name, in: bytes)
            MalformedFixture.write(value, at: nameOffset + distance, in: &bytes)
        }
    }

    /// Where a field lies after the name of the header it is in.
    enum HeaderField {
        // section_64: sectname[16], segname[16], then addr and size.
        static let sectionAddress = 32
        static let sectionSize = 40
        // segment_command_64: segname[16], then vmaddr, vmsize and fileoff.
        static let segmentAddress = 16
        static let segmentSize = 24
        static let segmentFileOffset = 32
    }

    /// A segment offset no file has: past the largest `Int`.
    static let impossibleFileOffset: UInt64 = 0xF2F4_5401_FB20_2CA1

    /// `MalformedChild`'s read-only data lying in `__LINKEDIT`, whose file
    /// offset is past the largest `Int`.
    static func readOnlyDataPastIntMax(_ bytes: inout Data, _ machO: MachOFile) throws {
        let child = try MalformedFixture.objCClass(named: "MalformedChild", in: machO)
        let linkEdit = try #require(machO.segments64.first { $0.segmentName == "__LINKEDIT" })
        // class_t: isa, superclass, cache, vtable, then data.
        MalformedFixture.write(UInt64(linkEdit.virtualMemoryAddress), at: child.offset + 32, in: &bytes)
        try headerField(
            of: "__LINKEDIT",
            at: HeaderField.segmentFileOffset,
            value: impossibleFileOffset
        )(&bytes, machO)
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
        let fileURL = try #require(machO.url)
        let fileSize = try #require(try FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int)
        #expect(resolved.offset > fileSize)
    }

    @Test("The damaged list of lists has one entry, whose list starts before the file")
    func damagedListOfListsLeadsBeforeTheFile() throws {
        let machO = try MalformedFixture.machOFile { try Self.listBeforeTheFile(from: ListSlot.methods, &$0, $1) }
        let child = try MalformedFixture.objCClass(named: "MalformedChild", in: machO)
        let listOfLists = try #require(child.classROData(in: machO)?.methodRelativeListList(in: machO))
        let entry = try #require(listOfLists.entries(in: machO).first)
        #expect(listOfLists.count == 1)
        #expect(entry.offset + entry.listOffset == -0x1000 + 8)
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

    // An offset that leads before the file is no unsigned one, whatever kind
    // of list it is an offset to.

    @Test("A method list that starts before the file is left out of its list of lists")
    func methodListBeforeTheFileIsLeftOut() async {
        await #expect(processExitsWith: .success) {
            let machO = try MalformedFixture.machOFile { try MalformedInputTests.listBeforeTheFile(from: MalformedInputTests.ListSlot.methods, &$0, $1) }
            let child = try MalformedFixture.objCClass(named: "MalformedChild", in: machO)
            let listOfLists = try #require(child.classROData(in: machO)?.methodRelativeListList(in: machO))
            guard listOfLists.lists(in: machO).isEmpty else { exit(2) }
        }
    }

    @Test("A property list that starts before the file is left out of its list of lists")
    func propertyListBeforeTheFileIsLeftOut() async {
        await #expect(processExitsWith: .success) {
            let machO = try MalformedFixture.machOFile { try MalformedInputTests.listBeforeTheFile(from: MalformedInputTests.ListSlot.properties, &$0, $1) }
            let child = try MalformedFixture.objCClass(named: "MalformedChild", in: machO)
            let listOfLists = try #require(child.classROData(in: machO)?.propertyRelativeListList(in: machO))
            guard listOfLists.lists(in: machO).isEmpty else { exit(2) }
        }
    }

    @Test("A protocol list that starts before the file is left out of its list of lists")
    func protocolListBeforeTheFileIsLeftOut() async {
        await #expect(processExitsWith: .success) {
            let machO = try MalformedFixture.machOFile { try MalformedInputTests.listBeforeTheFile(from: MalformedInputTests.ListSlot.protocols, &$0, $1) }
            let child = try MalformedFixture.objCClass(named: "MalformedChild", in: machO)
            let listOfLists = try #require(child.classROData(in: machO)?.protocolRelativeListList(in: machO))
            guard listOfLists.lists(in: machO).isEmpty else { exit(2) }
        }
    }

    @Test("A protocol list of more protocols than can be counted reads as none")
    func uncountableProtocolListReadsAsNoProtocols() async {
        await #expect(processExitsWith: .success) {
            let machO = try MalformedFixture.machOFile(damagedBy: MalformedInputTests.uncountableProtocolList)
            let child = try MalformedFixture.objCClass(named: "MalformedChild", in: machO)
            let protocolList = try #require(child.classROData(in: machO)?.protocolList(in: machO))
            guard (protocolList.protocols(in: machO) ?? []).isEmpty else { exit(2) }
        }
    }

    // Section and segment headers count addresses, sizes and offsets in
    // unsigned 64-bit fields: a damaged one can exceed every `Int`.

    /// In a file of its own a section is found by its offset, so its address
    /// takes nothing away.
    @Test("A class list whose section address exceeds every Int still reads")
    func classListAtAnAddressAboveIntMaxStillReads() async {
        await #expect(processExitsWith: .success) {
            let machO = try MalformedFixture.machOFile(
                damagedBy: MalformedInputTests.headerField(
                    of: "__objc_classlist",
                    at: MalformedInputTests.HeaderField.sectionAddress,
                    value: 0xFFFF_FFFF_FFFF_FFF0
                )
            )
            let names = (machO.objc.classes64 ?? []).compactMap { $0.classROData(in: machO)?.name(in: machO) }
            guard names.sorted() == ["MalformedBase", "MalformedChild"] else { exit(2) }
        }
    }

    @Test("A class list whose section size exceeds every Int reads as nothing")
    func classListLargerThanIntMaxReadsAsNothing() async {
        await #expect(processExitsWith: .success) {
            let machO = try MalformedFixture.machOFile(
                damagedBy: MalformedInputTests.headerField(
                    of: "__objc_classlist",
                    at: MalformedInputTests.HeaderField.sectionSize,
                    value: .max
                )
            )
            guard machO.objc.classes64 == nil else { exit(2) }
        }
    }

    @Test("A method list section whose size exceeds every Int reads as no method lists")
    func methodListSectionLargerThanIntMaxReadsAsNothing() async {
        await #expect(processExitsWith: .success) {
            let machO = try MalformedFixture.machOFile(
                damagedBy: MalformedInputTests.headerField(
                    of: "__objc_methlist",
                    at: MalformedInputTests.HeaderField.sectionSize,
                    value: .max
                )
            )
            guard machO.objc.methods == nil else { exit(2) }
        }
    }

    @Test("A class whose read-only data is past every Int has none")
    func readOnlyDataPastIntMaxReadsAsNone() async {
        await #expect(processExitsWith: .success) {
            let machO = try MalformedFixture.machOFile(damagedBy: MalformedInputTests.readOnlyDataPastIntMax)
            let classes = try #require(machO.objc.classes64)
            let names = classes.map { $0.classROData(in: machO)?.name(in: machO) }
            guard names.contains(nil), names.contains("MalformedBase") else { exit(2) }
        }
    }

    @Test("Zero-filled memory is told apart beside a segment larger than every Int")
    func zeroFilledMemoryBesideAnOversizedSegment() async {
        await #expect(processExitsWith: .success) {
            let machO = try MalformedFixture.machOFile(
                damagedBy: MalformedInputTests.headerField(
                    of: "__LINKEDIT",
                    at: MalformedInputTests.HeaderField.segmentSize,
                    value: .max
                )
            )
            let linkEdit = try #require(machO.segments64.first { $0.segmentName == "__LINKEDIT" })
            let address = linkEdit.layout.vmaddr
            guard !machO.isZeroFilled(atAddress: address) else { exit(2) }
            guard machO.isZeroFilled(atAddress: address + linkEdit.layout.filesize) else { exit(3) }
        }
    }

    @Test("Exported symbols of an image above every Int still lead into the file")
    func exportedSymbolsOfAnImageAboveIntMax() async {
        await #expect(processExitsWith: .success) {
            let machO = try MalformedFixture.machOFile(
                damagedBy: MalformedInputTests.headerField(
                    of: "__TEXT",
                    at: MalformedInputTests.HeaderField.segmentAddress,
                    value: 0xFFFF_FF80_0020_0000
                )
            )
            guard machO.objcOffsets(ofExportedSymbolOffsets: [0x100]) == [0x100] else { exit(2) }
        }
    }
}
