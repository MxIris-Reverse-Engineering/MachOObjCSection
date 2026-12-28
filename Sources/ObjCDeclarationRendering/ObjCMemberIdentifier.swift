/// The keys that tell the members of one class, protocol or category apart.
///
/// The member list of the indexer (``ObjCIndexing/ObjCInterfaceMember``) and
/// the regions the interface builder marks its members with take their keys
/// here, so that a key read in one is found in the other.
///
/// A declaration can list a selector twice: the linker folds a category into
/// a class of its own image, and both write the method. The runtime calls one
/// of them, the metadata holds both, and the interface prints both, so the
/// second is `-[Class selector] #2`. Number the members in the order the
/// metadata lists them. A rendering that leaves members out may number what is
/// left, as long as it leaves out every member of a name or none: one that
/// kept only the second of two would give it the first one's key.
package struct ObjCMemberIdentifierNumbering {
    private var occurrenceCounts: [String: Int] = [:]

    package init() {}

    package mutating func identifier(ofMethod selector: String, isClassMethod: Bool, inDeclarationNamed declarationName: String) -> String {
        numbered("\(isClassMethod ? "+" : "-")[\(declarationName) \(selector)]")
    }

    package mutating func identifier(ofProperty name: String, isClassProperty: Bool, inDeclarationNamed declarationName: String) -> String {
        numbered("@property \(isClassProperty ? "+" : "-")[\(declarationName) \(name)]")
    }

    /// An instance variable has no code, so only a region carries its key.
    package mutating func identifier(ofInstanceVariable name: String, inDeclarationNamed declarationName: String) -> String {
        numbered("@ivar [\(declarationName) \(name)]")
    }

    private mutating func numbered(_ identifier: String) -> String {
        let occurrenceCount = occurrenceCounts[identifier, default: 0] + 1
        occurrenceCounts[identifier] = occurrenceCount
        return occurrenceCount == 1 ? identifier : "\(identifier) #\(occurrenceCount)"
    }
}
