import AnkiKit
import Foundation

/// Pure logic behind the note-type list and the field manager: building a
/// copyable notetype, keeping names unique, and validating field names the way
/// the engine's `fix_name`/`ensure_names_unique` would (only a subset — the
/// engine stays authoritative and its errors still surface as alerts).
enum NotetypeCatalog {
    // MARK: - Creating / duplicating

    /// Prepares `source` to be handed to `addNotetype` under a new name.
    ///
    /// - `id = 0` asks the engine to allocate a new one.
    /// - Ordinals are cleared: the engine appends fields/templates in array
    ///   order and assigns final ordinals itself (E1), so carrying the source
    ///   ordinals through buys nothing and risks stale positions.
    /// - `originalStockKind` / `originalID` and the merge-on-import field and
    ///   template ids describe the *source*; a fresh user notetype must not
    ///   pretend to be stock or merge with the collection it came from.
    /// - Content (front/back/CSS/field configs) is copied as-is: "new" and
    ///   "duplicate" are the same operation, differing only in the source.
    static func copy(of source: Notetype, named name: String) -> Notetype {
        var copy = source
        copy.id = NotetypeID(0)
        copy.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.mtimeSecs = 0
        copy.usn = 0
        copy.config.originalStockKind = .unknown
        copy.config.originalID = nil

        copy.fields = source.fields.map { field in
            var field = field
            field.ord = nil
            field.config.id = nil
            field.config.tag = nil
            return field
        }

        copy.templates = source.templates.map { template in
            var template = template
            template.ord = nil
            template.mtimeSecs = 0
            template.usn = 0
            template.config.id = nil
            template.config.targetDeckID = DeckID(0)
            return template
        }

        return copy
    }

    // MARK: - Names

    /// `desired`, or `desired 2`, `desired 3`… when a notetype already owns the
    /// name. The engine's uniqueness check is an error rather than a rename, so
    /// the client resolves the collision first. Comparison is
    /// case-insensitive; an empty base falls back to "Note Type".
    static func uniqueName(_ desired: String, existing: [String]) -> String {
        let trimmed = desired.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? "Note Type" : trimmed
        let taken = Set(existing.map { $0.lowercased() })
        if !taken.contains(base.lowercased()) { return base }
        var suffix = 2
        while taken.contains("\(base) \(suffix)".lowercased()) {
            suffix += 1
        }
        return "\(base) \(suffix)"
    }

    // MARK: - Field names

    /// Mirrors the destructive half of the engine's `NoteField::fix_name`:
    /// `: { } "` are removed, then leading `# / ^` and whitespace are trimmed.
    /// Spaces inside the name are kept.
    static func sanitizedFieldName(_ raw: String) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        name.removeAll { $0 == ":" || $0 == "{" || $0 == "}" || $0 == "\"" }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        name = String(name.drop { character in
            character.isWhitespace || character == "#" || character == "/" || character == "^"
        })
        return name
    }

    /// Returns a user-facing message when `raw` cannot be used as a field name,
    /// or `nil` when it is acceptable. `excludingIndex` lets a rename ignore the
    /// field's own current name.
    static func fieldNameError(
        _ raw: String,
        existing: [String],
        excludingIndex: Int? = nil
    ) -> String? {
        let name = sanitizedFieldName(raw)
        if name.isEmpty {
            return "Field names can't be empty."
        }
        let others = existing.enumerated()
            .filter { $0.offset != excludingIndex }
            .map { $0.element.lowercased() }
        if others.contains(name.lowercased()) {
            return "A field named “\(name)” already exists."
        }
        return nil
    }

    // MARK: - Template reference rewrites

    /// Rewrites `{{Field}}`, `{{#Field}}`, `{{/Field}}`, `{{^Field}}`,
    /// `{{cloze:Field}}` and filter forms (`{{text:Field}}`) in every template
    /// when a field is renamed. The engine does the same on save (E1), but doing
    /// it here keeps the client-side validation and preview honest in between.
    static func applyingFieldRename(
        old: String,
        new: String,
        to notetype: Notetype
    ) -> Notetype {
        guard old != new else { return notetype }
        var notetype = notetype
        for index in notetype.templates.indices {
            notetype.templates[index].config.qFormat = replacingField(
                old,
                with: new,
                in: notetype.templates[index].config.qFormat
            )
            notetype.templates[index].config.aFormat = replacingField(
                old,
                with: new,
                in: notetype.templates[index].config.aFormat
            )
            notetype.templates[index].config.qFormatBrowser = replacingField(
                old,
                with: new,
                in: notetype.templates[index].config.qFormatBrowser
            )
            notetype.templates[index].config.aFormatBrowser = replacingField(
                old,
                with: new,
                in: notetype.templates[index].config.aFormatBrowser
            )
        }
        return notetype
    }

    /// Drops every reference to `field` from every template (including
    /// `{{#Field}}…{{/Field}}` sections). If a template would be left without
    /// any field reference, `fallbackField` is inserted so the result still
    /// passes the engine's template checks.
    static func applyingFieldRemoval(
        _ field: String,
        from notetype: Notetype,
        fallbackField: String?
    ) -> Notetype {
        var notetype = notetype
        let isCloze = notetype.config.kind == .cloze
        for index in notetype.templates.indices {
            var template = notetype.templates[index]
            template.config.qFormat = removingField(
                field,
                from: template.config.qFormat,
                fallbackField: fallbackField,
                isCloze: isCloze
            )
            template.config.aFormat = removingField(
                field,
                from: template.config.aFormat,
                fallbackField: fallbackField,
                isCloze: isCloze
            )
            template.config.qFormatBrowser = removingField(
                field,
                from: template.config.qFormatBrowser,
                fallbackField: nil,
                isCloze: isCloze
            )
            template.config.aFormatBrowser = removingField(
                field,
                from: template.config.aFormatBrowser,
                fallbackField: nil,
                isCloze: isCloze
            )
            notetype.templates[index] = template
        }
        return notetype
    }

    /// True when `template` references at least one notetype field (special
    /// fields such as `{{FrontSide}}`/`{{Tags}}` do not count).
    static func containsFieldReference(_ template: String) -> Bool {
        for inner in referenceBodies(in: template) {
            guard let (_, field) = splitReference(inner) else { continue }
            if !specialFields.contains(field) { return true }
        }
        return false
    }

    static func containsClozeReference(_ template: String) -> Bool {
        referenceBodies(in: template).contains { inner in
            inner.hasPrefix("cloze:")
        }
    }

    // MARK: - Reference parsing

    private static let specialFields: Set<String> = [
        "FrontSide", "Card", "CardFlag", "Deck", "Subdeck", "Tags", "Type", "CardID",
    ]

    private static let tokenPattern = try! NSRegularExpression(pattern: "\\{\\{([^{}]*)\\}\\}")
    private static func referenceBodies(in template: String) -> [String] {
        let range = NSRange(template.startIndex..<template.endIndex, in: template)
        return tokenPattern.matches(in: template, range: range).compactMap { match in
            Range(match.range(at: 1), in: template).map { String(template[$0]) }
        }
    }

    /// Splits a `{{…}}` body into the part that must be preserved (markers and
    /// filters) and the trailing field name: `cloze:Front` → ("cloze:", "Front"),
    /// `#Front` → ("#", "Front"), `text:Front` → ("text:", "Front").
    private static func splitReference(_ inner: String) -> (prefix: String, field: String)? {
        var body = inner
        var prefix = ""
        if let first = body.first, first == "#" || first == "/" || first == "^" {
            prefix = String(first)
            body.removeFirst()
        }
        let field: String
        if let colon = body.lastIndex(of: ":") {
            prefix += body[body.startIndex...colon]
            field = String(body[body.index(after: colon)...])
        } else {
            field = body
        }
        guard !field.isEmpty else { return nil }
        return (prefix, field)
    }

    /// Replaces the field name inside every reference token; markers and
    /// filters survive untouched.
    static func replacingField(_ old: String, with new: String, in template: String) -> String {
        guard !template.isEmpty else { return template }
        var result = template
        let range = NSRange(template.startIndex..<template.endIndex, in: template)
        let matches = tokenPattern.matches(in: template, range: range).reversed()
        for match in matches {
            guard
                let wholeRange = Range(match.range, in: result),
                let bodyRange = Range(match.range(at: 1), in: result),
                let (prefix, field) = splitReference(String(result[bodyRange])),
                field == old
            else { continue }
            result.replaceSubrange(wholeRange, with: "{{\(prefix)\(new)}}")
        }
        return result
    }

    /// Removes conditional sections for `field`, then its remaining tokens.
    /// `fallbackField` (when given) is prefixed if nothing references a field
    /// anymore; cloze notetypes get `{{cloze:fallback}}` instead.
    static func removingField(
        _ field: String,
        from template: String,
        fallbackField: String?,
        isCloze: Bool
    ) -> String {
        guard !template.isEmpty else { return template }
        var result = template

        let escaped = NSRegularExpression.escapedPattern(for: field)
        if let section = try? NSRegularExpression(
            pattern: "\\{\\{[#^]\(escaped)\\}\\}.*?\\{\\{/\(escaped)\\}\\}",
            options: [.dotMatchesLineSeparators]
        ) {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = section.stringByReplacingMatches(
                in: result,
                range: range,
                withTemplate: ""
            )
        }

        let range = NSRange(result.startIndex..<result.endIndex, in: result)
        let matches = tokenPattern.matches(in: result, range: range).reversed()
        var output = result
        for match in matches {
            guard
                let wholeRange = Range(match.range, in: output),
                let bodyRange = Range(match.range(at: 1), in: output),
                let (_, name) = splitReference(String(output[bodyRange])),
                name == field
            else { continue }
            output.removeSubrange(wholeRange)
        }
        result = output

        if let fallbackField, !fallbackField.isEmpty, !containsFieldReference(result) {
            let token = isCloze ? "{{cloze:\(fallbackField)}}" : "{{\(fallbackField)}}"
            result = token + result
        }
        return result
    }
}

