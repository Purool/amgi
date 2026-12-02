import XCTest

import AnkiKit
@testable import AmgiLite

/// Pure-logic coverage for the note-type lifecycle and field manager helpers:
/// copying a notetype for `addNotetype`, unique naming, field-name validation
/// and the template reference rewrites that keep the editor valid between a
/// field rename/delete and the engine's own save-time fixup.
final class NotetypeCatalogTests: XCTestCase {
    // MARK: - Fixtures

    private func makeNotetype(
        kind: Notetype.Kind = .normal,
        name: String = "Basic",
        fields: [String] = ["Front", "Back"],
        qFormat: String = "{{Front}}",
        aFormat: String = "{{FrontSide}}<hr>{{Back}}"
    ) -> Notetype {
        Notetype(
            id: NotetypeID(7),
            name: name,
            mtimeSecs: 123,
            usn: 4,
            config: .init(kind: kind, originalStockKind: .basic),
            fields: fields.enumerated().map { index, field in
                Notetype.Field(
                    ord: index,
                    name: field,
                    config: .init(sticky: true, fontName: "Helvetica", id: Int64(index + 1))
                )
            },
            templates: [
                .init(
                    ord: 0,
                    name: "Card 1",
                    config: .init(qFormat: qFormat, aFormat: aFormat, id: 99)
                ),
            ]
        )
    }

    // MARK: - Copy

    func testCopyResetsIdentityAndOrdinals() {
        let source = makeNotetype()
        let copy = NotetypeCatalog.copy(of: source, named: "  My Type  ")

        XCTAssertEqual(copy.id, NotetypeID(0))
        XCTAssertEqual(copy.name, "My Type")
        XCTAssertEqual(copy.mtimeSecs, 0)
        XCTAssertEqual(copy.usn, 0)
        XCTAssertEqual(copy.config.originalStockKind, .unknown)
        XCTAssertNil(copy.config.originalID)
        XCTAssertEqual(copy.fields.map(\.ord), [nil, nil], "new fields let the engine assign ordinals (E1)")
        XCTAssertEqual(copy.templates.map(\.ord), [nil])
        XCTAssertEqual(copy.fields.map(\.config.id), [nil, nil])
        XCTAssertNil(copy.templates.first?.config.id)
        // Content is preserved: a duplicate differs from the original only in
        // identity/bookkeeping.
        XCTAssertEqual(copy.fields.map(\.name), ["Front", "Back"])
        XCTAssertEqual(copy.fields.first?.config.fontName, "Helvetica")
        XCTAssertEqual(copy.templates.first?.config.qFormat, "{{Front}}")
        XCTAssertEqual(copy.config.kind, source.config.kind)
    }

    // MARK: - Names

    func testUniqueNameAppendsSuffix() {
        XCTAssertEqual(NotetypeCatalog.uniqueName("Basic", existing: ["Cloze"]), "Basic")
        XCTAssertEqual(
            NotetypeCatalog.uniqueName("Basic", existing: ["basic"]),
            "Basic 2",
            "uniqueness is case-insensitive"
        )
        XCTAssertEqual(
            NotetypeCatalog.uniqueName("Basic", existing: ["Basic", "Basic 2"]),
            "Basic 3"
        )
        XCTAssertEqual(NotetypeCatalog.uniqueName("   ", existing: []), "Note Type")
    }

    // MARK: - Field names

    func testSanitizedFieldNameMatchesEngineFixName() {
        XCTAssertEqual(
            NotetypeCatalog.sanitizedFieldName("  # /^ t:e{s\"t} field name #/^  "),
            "test field name #/^"
        )
        XCTAssertEqual(NotetypeCatalog.sanitizedFieldName("Front"), "Front")
    }

    func testFieldNameErrorRejectsEmptyAndDuplicate() {
        XCTAssertNotNil(NotetypeCatalog.fieldNameError("   ", existing: ["Front"]))
        XCTAssertNotNil(NotetypeCatalog.fieldNameError("front", existing: ["Front"]))
        XCTAssertNil(
            NotetypeCatalog.fieldNameError("front", existing: ["Front"], excludingIndex: 0),
            "a field may keep its own name while being renamed"
        )
        XCTAssertNil(NotetypeCatalog.fieldNameError("Extra", existing: ["Front"]))
    }

    // MARK: - Template rewrites

    func testFieldRenameRewritesMarkersFiltersAndCloze() {
        let notetype = makeNotetype(
            fields: ["Front", "Back"],
            qFormat: "{{Front}} {{#Front}}x{{/Front}} {{cloze:Front}} {{text:Front}} {{Back}}",
            aFormat: "{{FrontSide}} {{Back}}"
        )

        let renamed = NotetypeCatalog.applyingFieldRename(old: "Front", new: "Question", to: notetype)
        let template = renamed.templates[0].config

        XCTAssertEqual(
            template.qFormat,
            "{{Question}} {{#Question}}x{{/Question}} {{cloze:Question}} {{text:Question}} {{Back}}"
        )
        XCTAssertEqual(template.aFormat, "{{FrontSide}} {{Back}}")
        XCTAssertTrue(template.qFormat.contains("{{#Question}}"))
    }

    func testFieldRemovalDropsSectionsAndTokens() {
        let notetype = makeNotetype(
            fields: ["Front", "Extra", "Back"],
            qFormat: "{{#Extra}}gone{{/Extra}}{{Front}} {{Extra}} {{#Extra}}x{{/Extra}}",
            aFormat: "{{FrontSide}}<hr>{{Back}} {{Extra}}"
        )

        let edited = NotetypeCatalog.applyingFieldRemoval(
            "Extra",
            from: notetype,
            fallbackField: "Front"
        )
        let template = edited.templates[0].config

        XCTAssertFalse(template.qFormat.contains("Extra"), "field references must be gone")
        XCTAssertTrue(template.qFormat.contains("{{Front}}"))
        XCTAssertTrue(template.aFormat.contains("{{Back}}"))
        XCTAssertFalse(template.aFormat.contains("Extra"))
        XCTAssertFalse(template.aFormat.contains("gone"))
    }

    func testFieldRemovalInsertsFallbackWhenNothingIsLeft() {
        let notetype = makeNotetype(
            fields: ["Front"],
            qFormat: "{{Front}}",
            aFormat: "{{Front}}"
        )

        let edited = NotetypeCatalog.applyingFieldRemoval(
            "Front",
            from: notetype,
            fallbackField: "Back"
        )
        XCTAssertEqual(edited.templates[0].config.qFormat, "{{Back}}")
        XCTAssertEqual(edited.templates[0].config.aFormat, "{{Back}}")
    }

    func testClozeFallbackUsesClozeFilter() {
        let notetype = makeNotetype(kind: .cloze, fields: ["Text"], qFormat: "{{cloze:Text}}")

        let edited = NotetypeCatalog.applyingFieldRemoval(
            "Text",
            from: notetype,
            fallbackField: "Body"
        )
        XCTAssertEqual(edited.templates[0].config.qFormat, "{{cloze:Body}}")
    }

    func testSpecialFieldsDoNotCountAsFieldReferences() {
        XCTAssertFalse(NotetypeCatalog.containsFieldReference("{{FrontSide}}"))
        XCTAssertFalse(NotetypeCatalog.containsFieldReference("{{Tags}} {{Deck}}"))
        XCTAssertTrue(NotetypeCatalog.containsFieldReference("{{Front}}"))
        XCTAssertTrue(NotetypeCatalog.containsFieldReference("{{#Front}}{{/Front}}"))
    }

    // MARK: - Draft integration

    func testFieldRenameIsDirtyButNotStructural() {
        var draft = NotetypeDraft(makeNotetype())
        draft.renameField(at: 0, to: "Question")

        XCTAssertTrue(draft.isDirty)
        XCTAssertFalse(draft.hasStructuralChange, "renames keep ordinals, so no full sync (E2)")
        XCTAssertEqual(draft.fieldNames, ["Question", "Back"])
        XCTAssertTrue(draft.notetype.templates[0].config.qFormat.contains("{{Question}}"))
    }

    func testFieldRemovalIsStructuralAndKeepsTemplatesValid() {
        var draft = NotetypeDraft(makeNotetype(
            fields: ["Front", "Extra"],
            qFormat: "{{Front}}{{Extra}}",
            aFormat: "{{FrontSide}}<hr>{{Front}}"
        ))
        draft.removeField(at: 1)

        XCTAssertTrue(draft.hasStructuralChange)
        XCTAssertEqual(draft.fieldNames, ["Front"])
        XCTAssertEqual(draft.notetype.templates[0].config.qFormat, "{{Front}}")
        XCTAssertNil(draft.validationMessage, "the draft must still pass the client-side template check")
    }

    func testMovingFieldsStillReportsStructuralChange() {
        var draft = NotetypeDraft(makeNotetype(fields: ["A", "B", "C"]))
        draft.moveField(from: 0, to: 2)

        XCTAssertEqual(draft.fieldNames, ["B", "C", "A"])
        XCTAssertTrue(draft.hasStructuralChange)
    }
}
