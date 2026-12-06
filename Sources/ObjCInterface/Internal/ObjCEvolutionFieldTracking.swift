import ObjCDeclarationRendering
import ObjCMetadataSource
import ObjCTypeDecodeKit
import Semantic

// MARK: - Splitting one rendering

/// An expanded struct or union of one ivar rendering, split at its fields,
/// so the merged header can annotate each field on its own line rather than
/// squeeze the whole struct onto the ivar's.
///
/// The lines are the rendering's own, indentation included: the opening
/// line is the ivar's first line (or a nested field's), each field holds the
/// lines the renderer wrote for it, and the closing line carries the
/// declarator (`} _flags;`, `} *_stack;`, `} _tables[2];`).
struct ObjCEvolutionAggregateLines: Sendable {
    /// `struct {`, `const struct Name {`.
    let openingLine: SemanticString
    let fields: [ObjCEvolutionFieldLines]
    /// `} _flags;`.
    let closingLine: SemanticString

    /// Whether `other` opens and closes with the same text: the same kind,
    /// name, modifiers and declarator, so that only fields differ.
    func hasSameShell(as other: ObjCEvolutionAggregateLines) -> Bool {
        openingLine.string == other.openingLine.string && closingLine.string == other.closingLine.string
    }

    /// The opening and closing lines around an ellipsis,
    /// `struct __flags { … } _flags;`: one side of a change to the shell,
    /// whose fields the field lines state.
    var shellText: String {
        ObjCEvolutionMarking.singleLine(openingLine) + " … " + ObjCEvolutionMarking.singleLine(closingLine)
    }

    /// The change from `older` to `newer` as the line opening the struct
    /// states it: the two shells when they differ, else just where it
    /// changed, since the fields state what.
    static func openingChange(from older: ObjCEvolutionAggregateLines, to newer: ObjCEvolutionAggregateLines) -> ObjCEvolutionAnnotation.Event.Change {
        newer.hasSameShell(as: older) ? .modified(old: nil, new: nil) : .modified(old: older.shellText, new: newer.shellText)
    }

    /// `rendering`, an ivar's, split at the fields of the struct or union its
    /// type leads to through arrays, pointers and modifiers; `nil` when the
    /// rendering does not expand one, when no field of it has a name, when
    /// two share one, or when the fields rendered one by one do not line up
    /// with `rendering`.
    ///
    /// A struct whose fields all lack names renders them by position (`x0`,
    /// `x1`, …), so one inserted field would shift every name after it:
    /// such a struct is compared as a whole. An unnamed field among named
    /// ones — an anonymous union, a padding bit field — is keyed by its place
    /// among the unnamed fields.
    static func make<MachO: ObjCMetadataSource>(
        rendering: SemanticString,
        type: ObjCType?,
        context: ObjCRenderingContext<MachO>
    ) -> ObjCEvolutionAggregateLines? {
        // An ivar renders its type at level 1, so its fields at level 2.
        make(lines: ObjCEvolutionMarking.lines(of: rendering), type: type, level: 1, context: context)
    }

    private static func make<MachO: ObjCMetadataSource>(
        lines: [SemanticString],
        type: ObjCType?,
        level: Int,
        context: ObjCRenderingContext<MachO>
    ) -> ObjCEvolutionAggregateLines? {
        guard lines.count >= 2,
              let type,
              let fields = aggregateFields(of: type),
              !fields.isEmpty,
              let keys = fieldKeys(of: fields)
        else { return nil }

        var fieldLines: [ObjCEvolutionFieldLines] = []
        var lineIndex = 1
        let closingLineIndex = lines.count - 1
        for (fieldIndex, field) in fields.enumerated() {
            // The renderer writes each field this way inside the braces, its
            // first line indented by the member list around it.
            let standaloneLines = ObjCEvolutionMarking.lines(
                of: field.semanticString(fallbackName: "x\(fieldIndex)", level: level + 1, context: context)
            )
            guard let standaloneFirstLine = standaloneLines.first,
                  lineIndex + standaloneLines.count <= closingLineIndex
            else { return nil }
            let slice = Array(lines[lineIndex ..< lineIndex + standaloneLines.count])
            guard String(slice[0].string.drop { $0 == " " }) == standaloneFirstLine.string else { return nil }
            fieldLines.append(ObjCEvolutionFieldLines(
                key: keys[fieldIndex],
                lines: slice,
                aggregate: slice.count > 1 ? make(lines: slice, type: field.type, level: level + 1, context: context) : nil
            ))
            lineIndex += standaloneLines.count
        }
        guard lineIndex == closingLineIndex else { return nil }
        return ObjCEvolutionAggregateLines(openingLine: lines[0], fields: fieldLines, closingLine: lines[closingLineIndex])
    }

    /// The fields of the struct or union `type` declares, looking through the
    /// arrays, pointers and modifiers a declaration writes around it.
    private static func aggregateFields(of type: ObjCType) -> [ObjCField]? {
        switch type {
        case .struct(_, let fields), .union(_, let fields):
            fields
        case .array(let elementType, _), .pointer(let elementType), .modified(_, let elementType):
            aggregateFields(of: elementType)
        default:
            nil
        }
    }

    /// Each field's name, or `#<n>` for the n-th unnamed one; `nil` when no
    /// field has a name or two share one.
    private static func fieldKeys(of fields: [ObjCField]) -> [String]? {
        var keys: [String] = []
        var unnamedFieldCount = 0
        for field in fields {
            if let name = field.name, !name.isEmpty {
                keys.append(name)
            } else {
                keys.append("#\(unnamedFieldCount)")
                unnamedFieldCount += 1
            }
        }
        guard unnamedFieldCount < fields.count, Set(keys).count == keys.count else { return nil }
        return keys
    }
}

/// One field of an ``ObjCEvolutionAggregateLines``.
struct ObjCEvolutionFieldLines: Sendable {
    /// The field's name; `#0`, `#1`, … for the unnamed fields in order.
    let key: String
    /// The field's lines as the whole rendering holds them, indentation
    /// included; more than one when the field is an expanded struct or union.
    let lines: [SemanticString]
    /// Set when the field is itself an expanded struct or union that splits.
    let aggregate: ObjCEvolutionAggregateLines?

    /// The field's text, for telling two versions of it apart.
    var text: String {
        lines.map(\.string).joined(separator: "\n")
    }
}

// MARK: - Merging across versions

/// Lays out an ivar's expanded struct or union across the versions, each
/// field annotated on its own line.
///
/// The fields are matched by key. They follow the newest version's order,
/// and a field the newest version no longer has stays right after the field
/// that preceded it where it last appeared — the rule members follow
/// (``ObjCEvolutionMemberLayout/interleaving(_:into:)``). A field is present
/// in a version where the enclosing struct is present and has it, and its
/// events compare each version the enclosing struct is present in with the
/// one before that it was present in: the field's own changes, never the
/// enclosing struct's arrival or departure, which its own line states.
///
/// The lines that open and close the struct are the newest version's. Where
/// a version opens or closes it differently — a struct name the encoding
/// dropped, another array dimension — the opening line states the two
/// shells (``ObjCEvolutionAggregateLines/openingChange(from:to:)``) and the
/// fields are compared all the same.
enum ObjCEvolutionFieldMerging {
    /// The aggregate's lines, or `nil` when no version has it.
    ///
    /// - Parameters:
    ///   - aggregatesByVersion: The aggregate in each version; `nil` where
    ///     the ivar, or the enclosing field, is absent.
    ///   - openingAnnotation: The annotation of the aggregate's first line —
    ///     the ivar's own, or the enclosing field's.
    ///   - openingIndentLevel: The first line's indentation level when its
    ///     text carries none, as an ivar's first line does. Every other line
    ///     carries its indentation in its text.
    static func lines(
        of aggregatesByVersion: [ObjCEvolutionAggregateLines?],
        openingAnnotation: ObjCEvolutionAnnotation?,
        openingIndentLevel: Int
    ) -> [ObjCEvolutionLine]? {
        guard let newestAggregate = aggregatesByVersion.last(where: { $0 != nil }) ?? nil else { return nil }

        var mergedKeys: [String] = []
        for aggregate in aggregatesByVersion.reversed() {
            guard let aggregate else { continue }
            mergedKeys = ObjCEvolutionMemberLayout.interleaving(aggregate.fields.map(\.key), into: mergedKeys)
        }

        var openingLine = indentedLine(newestAggregate.openingLine, annotation: openingAnnotation)
        if openingLine.indentLevel == 0 {
            openingLine = ObjCEvolutionLine(content: openingLine.content, indentLevel: openingIndentLevel, annotation: openingAnnotation)
        }
        var lines = [openingLine]
        let enclosingPresence = aggregatesByVersion.map { $0 != nil }
        for key in mergedKeys {
            let fieldsByVersion = aggregatesByVersion.map { aggregate in
                aggregate?.fields.first { $0.key == key }
            }
            lines += fieldLines(fieldsByVersion, enclosingPresence: enclosingPresence)
        }
        lines.append(indentedLine(newestAggregate.closingLine))
        return lines
    }

    /// One field's lines: its own annotation on the first, and, for a nested
    /// struct or union that splits in every version having it, each of its
    /// fields annotated in turn.
    private static func fieldLines(
        _ fieldsByVersion: [ObjCEvolutionFieldLines?],
        enclosingPresence: [Bool]
    ) -> [ObjCEvolutionLine] {
        guard let newestField = fieldsByVersion.last(where: { $0 != nil }) ?? nil else { return [] }
        let nestedAggregatesByVersion = fieldsByVersion.map { $0?.aggregate }
        let tracksNestedFields = fieldsByVersion.indices.allSatisfy { versionIndex in
            fieldsByVersion[versionIndex] == nil || nestedAggregatesByVersion[versionIndex] != nil
        }

        var events: [ObjCEvolutionAnnotation.Event] = []
        var previousVersionIndex: Int?
        for versionIndex in enclosingPresence.indices where enclosingPresence[versionIndex] {
            if let previousVersionIndex {
                switch (fieldsByVersion[previousVersionIndex], fieldsByVersion[versionIndex]) {
                case (nil, nil):
                    break
                case (nil, .some):
                    events.append(ObjCEvolutionAnnotation.Event(versionIndex: versionIndex, change: .added))
                case (.some, nil):
                    events.append(ObjCEvolutionAnnotation.Event(versionIndex: versionIndex, change: .removed))
                case (.some(let oldField), .some(let newField)) where oldField.text != newField.text:
                    // A nested struct tracked field by field states its
                    // changes on its fields; its own line keeps where it
                    // changed, and its shells when they differ.
                    let change: ObjCEvolutionAnnotation.Event.Change
                    if tracksNestedFields, let oldAggregate = oldField.aggregate, let newAggregate = newField.aggregate {
                        change = ObjCEvolutionAggregateLines.openingChange(from: oldAggregate, to: newAggregate)
                    } else {
                        change = .modified(old: ObjCEvolutionMarking.singleLine(text: oldField.text), new: ObjCEvolutionMarking.singleLine(text: newField.text))
                    }
                    events.append(ObjCEvolutionAnnotation.Event(versionIndex: versionIndex, change: change))
                case (.some, .some):
                    break
                }
            }
            previousVersionIndex = versionIndex
        }
        let annotation = events.isEmpty ? nil : ObjCEvolutionAnnotation(
            subject: nil,
            presence: fieldsByVersion.map { $0 != nil },
            events: events
        )

        if tracksNestedFields,
           let nestedLines = lines(of: nestedAggregatesByVersion, openingAnnotation: annotation, openingIndentLevel: 0) {
            return nestedLines
        }
        return newestField.lines.enumerated().map { lineIndex, line in
            indentedLine(line, annotation: lineIndex == 0 ? annotation : nil)
        }
    }

    /// `content` with its leading indentation turned into an indentation
    /// level, so an annotation that does not fit moves one level deeper than
    /// the line itself; unchanged when the indentation is no whole number of
    /// levels.
    static func indentedLine(_ content: SemanticString, annotation: ObjCEvolutionAnnotation? = nil) -> ObjCEvolutionLine {
        let leadingSpaceCount = content.string.prefix { $0 == " " }.count
        guard leadingSpaceCount > 0, leadingSpaceCount.isMultiple(of: ObjCEvolutionMarking.indentWidth) else {
            return ObjCEvolutionLine(content: content, annotation: annotation)
        }
        var remainingSpaceCount = leadingSpaceCount
        var components: [AtomicComponent] = []
        for component in content.components {
            guard remainingSpaceCount > 0 else {
                components.append(component)
                continue
            }
            let componentLength = component.string.count
            if componentLength <= remainingSpaceCount {
                remainingSpaceCount -= componentLength
            } else {
                components.append(AtomicComponent(string: String(component.string.dropFirst(remainingSpaceCount)), type: component.type))
                remainingSpaceCount = 0
            }
        }
        return ObjCEvolutionLine(
            content: SemanticString(components: components),
            indentLevel: leadingSpaceCount / ObjCEvolutionMarking.indentWidth,
            annotation: annotation
        )
    }
}
