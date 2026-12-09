import ObjCDiffing
import ObjCDump
import ObjCIndexing
import ObjCMetadataSource

/// The bridge from an indexed binary to the diff engine's input (proposal
/// 0006) — the counterpart of MachOSwiftSection's
/// `SwiftDiffableInterfaceBuilder`.
///
/// Wraps a **prepared** `ObjCInterfaceIndexer` (the caller runs `prepare()`
/// first, same contract as `ObjCInterfaceBuilder`) and assembles the
/// `ObjCAPIModule` the differ freezes. Only each class's own declaration
/// (the first element of `ObjCInterfaceIndexer.classInfoChain(forName:in:)`)
/// is included — the rest of the chain is the superclasses, whose members
/// belong to the superclasses' own containers. The classes a host supplied
/// to the indexer are included the same way, through
/// `ObjCInterfaceIndexer.suppliedClassInfoChain(forName:in:)`. Every
/// declaration is parsed as the module is assembled, with one
/// `ObjCResolutionSession` for the whole module, released when it is done.
/// Names are walked in sorted order so the assembled module (and therefore
/// the frozen snapshot) is deterministic across runs.
public struct ObjCAPISnapshotBuilder<MachO: ObjCMetadataSource> {
    private let indexer: ObjCInterfaceIndexer<MachO>

    public init(indexer: ObjCInterfaceIndexer<MachO>) {
        self.indexer = indexer
    }

    public func module() -> ObjCAPIModule {
        let session = ObjCResolutionSession()
        return ObjCAPIModule(
            classes: indexer.classNames.sorted().compactMap { className in
                indexer.classInfoChain(forName: className, in: session)?.first
                    ?? indexer.suppliedClassInfoChain(forName: className, in: session)?.first
            },
            protocols: indexer.protocolNames.sorted().compactMap { protocolName in
                indexer.protocolInfo(forName: protocolName, in: session)
            },
            categories: indexer.categoryNames.sorted().compactMap { categoryUniqueName in
                indexer.categoryInfo(forName: categoryUniqueName, in: session)
            }
        )
    }

    public func snapshot() -> ObjCAPISnapshot {
        ObjCAPIDiffer().snapshot(of: module())
    }
}
