import AnkiKit

/// Working copy of one notetype. The editor mutates only templates in this
/// round; field mutation helpers exist for the P1 fields screen and for the
/// structural-change tests.
struct NotetypeDraft {
    let baseline: Notetype
    var notetype: Notetype

    init(_ notetype: Notetype) {
        self.baseline = notetype
        self.notetype = notetype
    }

    /// Re-wraps an edited notetype while keeping the original save baseline.
    /// Used when a child screen (the field manager) hands edits back.
    init(baseline: Notetype, notetype: Notetype) {
        self.baseline = baseline
        self.notetype = notetype
    }

    // MARK: - Templates

    var templates: [Notetype.Template] { notetype.templates }

    func template(at index: Int) -> Notetype.Template? {
        guard templates.indices.contains(index) else { return nil }
        return templates[index]
    }

    mutating func updateTemplate(at index: Int, _ body: (inout Notetype.Template) -> Void) {
        guard notetype.templates.indices.contains(index) else { return }
        body(&notetype.templates[index])
    }

    mutating func appendTemplate(named name: String) {
        // `ord = nil` tells the engine to append and assign the next ordinal.
        notetype.templates.append(.init(ord: nil, name: name))
    }

    mutating func removeTemplate(at index: Int) {
        guard notetype.templates.indices.contains(index) else { return }
        notetype.templates.remove(at: index)
    }

    // MARK: - Fields

    var fieldNames: [String] { notetype.fields.map(\.name) }

    /// Appends a field. E1: a new field must carry `ord == nil`; the engine
    /// assigns the next ordinal and appends it at the end.
    @discardableResult
    mutating func appendField(named name: String) -> Notetype.Field {
        let field = Notetype.Field(ord: nil, name: name)
        notetype.fields.append(field)
        return field
    }

    mutating func removeField(at index: Int) {
        guard notetype.fields.indices.contains(index) else { return }
        let removed = notetype.fields[index].name
        notetype.fields.remove(at: index)
        // Keep templates valid: drop the removed field's references (the engine
        // would do the same on save, but the editor validates before saving).
        notetype = NotetypeCatalog.applyingFieldRemoval(
            removed,
            from: notetype,
            fallbackField: notetype.fields.first?.name
        )
    }

    /// Renames a field while keeping its `ord`: a rename is a mapping the
    /// engine applies to templates (E1), not a structural change.
    mutating func renameField(at index: Int, to name: String) {
        guard notetype.fields.indices.contains(index) else { return }
        let old = notetype.fields[index].name
        let new = NotetypeCatalog.sanitizedFieldName(name)
        guard !new.isEmpty, old != new else { return }
        notetype.fields[index].name = new
        notetype = NotetypeCatalog.applyingFieldRename(old: old, new: new, to: notetype)
    }

    mutating func updateField(at index: Int, _ body: (inout Notetype.Field) -> Void) {
        guard notetype.fields.indices.contains(index) else { return }
        body(&notetype.fields[index])
    }

    mutating func moveField(from source: Int, to destination: Int) {
        guard
            notetype.fields.indices.contains(source),
            destination >= 0,
            destination <= notetype.fields.count
        else { return }
        let field = notetype.fields.remove(at: source)
        let target = min(destination, notetype.fields.count)
        notetype.fields.insert(field, at: target)
    }

    /// Applies a drag reorder reported by the diffable data source: `indices`
    /// is the final order expressed as original array positions.
    mutating func reorderFields(byOriginalIndices indices: [Int]) {
        guard
            indices.count == notetype.fields.count,
            Set(indices) == Set(notetype.fields.indices)
        else { return }
        notetype.fields = indices.map { notetype.fields[$0] }
    }

    // MARK: - Output

    func apply() -> Notetype { notetype }

    var isDirty: Bool { notetype != baseline }

    /// Fields/templates added, removed or reordered force a full sync (E2).
    /// Renaming a field or template, or editing template text, does not:
    /// ordinals are positional, so a structural change is a count change, an
    /// explicit ordinal that no longer matches the array index, or a field
    /// order that no longer matches the saved one. The name-multiset fallback
    /// exists for drafts built without ordinals (tests, freshly appended
    /// fields): a reorder preserves the names, a rename does not.
    var hasStructuralChange: Bool {
        if notetype.fields.count != baseline.fields.count {
            return true
        }
        for (index, field) in notetype.fields.enumerated() {
            if let ord = field.ord, ord != index {
                return true
            }
        }
        let currentNames = notetype.fields.map(\.name)
        let baselineNames = baseline.fields.map(\.name)
        if currentNames.sorted() == baselineNames.sorted(), currentNames != baselineNames {
            return true
        }
        if notetype.templates.count != baseline.templates.count {
            return true
        }
        for (index, template) in notetype.templates.enumerated() {
            if let ord = template.ord, ord != index {
                return true
            }
        }
        return false
    }

    /// True when the draft has fields the saved notetype lacks — their
    /// `{{Field}}` references cannot render until those fields are saved (E4).
    var hasUnsavedNewFields: Bool {
        notetype.fields.count > baseline.fields.count
    }

    var validationMessage: String? {
        templateValidationMessage(for: notetype)
    }

    /// Insertion tokens offered above the keyboard.
    var fieldTokens: [String] {
        notetype.fields.map { "{{\($0.name)}}" } + ["{{FrontSide}}"]
    }
}
