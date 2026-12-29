import Testing
@testable import ObjCDiffing

/// `BOOL` is a `signed char` on x86_64 macOS and a C `bool` on arm64, so one
/// declaration is encoded `c` in one build and `B` in the other. An axis that
/// joins the last Intel-only systems to the Apple silicon ones compares the
/// two, and no such pair is a change.
@Suite("BOOL encodings across architectures")
struct BoolEncodingComparisonTests {
    private let differ = ObjCAPIDiffer()
    private let evolutionBuilder = ObjCAPIEvolutionBuilder()

    private func snapshot(payload: String, kind: ObjCMemberKind = .instanceMethod) -> ObjCAPISnapshot {
        ObjCAPISnapshot(classes: [
            Fixtures.containerSnapshot(key: "class:Widget", name: "Widget", members: [
                Fixtures.record(identity: "member", payload: payload, kind: kind),
            ]),
        ])
    }

    /// Whether the two-sided differ and the evolution each report a change
    /// from one payload to the other.
    private func reportsChange(from oldPayload: String, to newPayload: String) throws -> (diff: Bool, evolution: Bool) {
        let oldSnapshot = snapshot(payload: oldPayload)
        let newSnapshot = snapshot(payload: newPayload)
        let diff = differ.diff(old: oldSnapshot, new: newSnapshot)
        let evolution = try evolutionBuilder.evolution(
            of: [oldSnapshot, newSnapshot],
            versions: [ObjCAPIVersionDescriptor(label: "10.15"), ObjCAPIVersionDescriptor(label: "11.0")]
        )
        return (!diff.classes.isEmpty, !evolution.classes.isEmpty)
    }

    @Test("A BOOL encoded for another architecture is no change", arguments: [
        ("enc:c16@0:8", "enc:B16@0:8"),
        ("enc:v24@0:8c16c20", "enc:v24@0:8B16B20"),
        ("enc:c", "enc:B"),
        ("enc:^c", "enc:^B"),
        ("enc:[4c]", "enc:[4B]"),
        ("enc:@?<v@?c>", "enc:@?<v@?B>"),
        ("enc:{Flags=\"isActive\"c\"count\"q}", "enc:{Flags=\"isActive\"B\"count\"q}"),
        ("enc:{(anonymous namespace)::Flags=cq}", "enc:{(anonymous namespace)::Flags=Bq}"),
        ("attr:Tc,N,GisHidden", "attr:TB,N,GisHidden"),
        ("attr:T{Flags=cc},R|optional:1", "attr:T{Flags=BB},R|optional:1"),
    ])
    func boolOfAnotherArchitectureIsNoChange(signedCharPayload: String, boolPayload: String) throws {
        let forward = try reportsChange(from: signedCharPayload, to: boolPayload)
        #expect(!forward.diff)
        #expect(!forward.evolution)
        let backward = try reportsChange(from: boolPayload, to: signedCharPayload)
        #expect(!backward.diff)
        #expect(!backward.evolution)
    }

    /// The two letters mean `BOOL` only where a type is encoded: in a class,
    /// struct or accessor name they are letters.
    @Test("Any other difference is still a change", arguments: [
        ("enc:c16@0:8", "enc:q16@0:8"),
        ("enc:C16@0:8", "enc:B16@0:8"),
        ("enc:@\"Mac\"", "enc:@\"MaB\""),
        ("enc:{Tac=q}", "enc:{TaB=q}"),
        ("enc:{Tac}", "enc:{TaB}"),
        ("enc:(Tac=q)", "enc:(TaB=q)"),
        ("enc:{Flags=\"ac\"q}", "enc:{Flags=\"aB\"q}"),
        ("enc:{(anonymous namespace)::c=q}", "enc:{(anonymous namespace)::B=q}"),
        ("attr:TB,N,Gac", "attr:TB,N,GaB"),
        ("attr:T{Pair=qq},N,Gac", "attr:T{Pair=qq},N,GaB"),
        ("enc:c16@0:8|optional:0", "enc:B16@0:8|optional:1"),
        ("enc:c16@0:8", "enc:B20@0:8c16"),
        ("super:Mac", "super:MaB"),
    ])
    func anyOtherDifferenceIsStillAChange(oldPayload: String, newPayload: String) throws {
        let change = try reportsChange(from: oldPayload, to: newPayload)
        #expect(change.diff)
        #expect(change.evolution)
    }
}
