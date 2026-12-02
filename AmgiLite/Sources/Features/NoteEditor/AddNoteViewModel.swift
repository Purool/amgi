import AnkiKit
import Foundation

/// State machine for the add-note screen: loads notetypes and decks, allocates a
/// blank field array for the selected notetype (`newNoteTemplate`), and adds
/// the note through `NoteEditingServicing`.
///
/// The engine will happily store an all-empty note but generate zero cards
/// (E15), so the first field is validated here before Add becomes tappable.
@MainActor
final class AddNoteViewModel {
    enum State {
        case loading
        case content
        case error(String)
    }

    private(set) var state: State = .loading {
        didSet { onStateChange?(state) }
    }

    private(set) var notetypes: [NotetypeNameId] = []
    private(set) var decks: [DeckRow] = []
    private(set) var selectedNotetypeIndex = 0
    private(set) var selectedDeckIndex = 0
    private(set) var fieldNames: [String] = []
    private(set) var fields: [String] = []
    private(set) var tags = ""

    var onStateChange: ((State) -> Void)?

    private let services: LiteServices
    private let session: CollectionSession
    private var template: NewNoteTemplate?

    init(services: LiteServices, session: CollectionSession) {
        self.services = services
        self.session = session
    }

    // MARK: - Derived

    var selectedNotetypeName: String {
        notetypes.indices.contains(selectedNotetypeIndex)
            ? notetypes[selectedNotetypeIndex].name
            : "—"
    }

    var selectedDeckName: String {
        decks.indices.contains(selectedDeckIndex) ? decks[selectedDeckIndex].fullName : "—"
    }

    var fieldCount: Int { fields.count }

    func fieldName(at index: Int) -> String {
        fieldNames.indices.contains(index) ? fieldNames[index] : "Field \(index + 1)"
    }

    // MARK: - Loading

    func load() {
        state = .loading
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.session.ensureOpen()
                let names = try await self.services.notetypes.names()
                self.notetypes = names.sorted {
                    $0.name.localizedStandardCompare($1.name) == .orderedAscending
                }
                self.decks = try await self.services.decks.deckTree()
                    .filter { !$0.isFiltered }

                guard !self.notetypes.isEmpty else {
                    self.state = .error("This collection has no note types.")
                    return
                }
                guard !self.decks.isEmpty else {
                    self.state = .error("This collection has no deck to add the note to.")
                    return
                }

                if let basic = self.notetypes.firstIndex(where: { $0.name == "Basic" }) {
                    self.selectedNotetypeIndex = basic
                }
                self.selectedDeckIndex = 0
                try await self.loadTemplate()
                self.state = .content
            } catch {
                self.state = .error(ErrorMessages.text(for: error))
            }
        }
    }

    /// Re-allocates the blank field array for the selected notetype. Existing
    /// text cannot be carried across a field-count change, so it is dropped —
    /// the UI warns by rebuilding the fields section.
    func selectNotetype(at index: Int) async throws {
        guard notetypes.indices.contains(index), index != selectedNotetypeIndex else { return }
        selectedNotetypeIndex = index
        try await loadTemplate()
        state = .content
    }

    func selectDeck(at index: Int) {
        guard decks.indices.contains(index) else { return }
        selectedDeckIndex = index
    }

    private func loadTemplate() async throws {
        let notetypeID = notetypes[selectedNotetypeIndex].id
        let template = try await services.noteEditing.newNoteTemplate(notetypeID: notetypeID)
        self.template = template
        let notetype = try await services.notetypes.notetype(id: notetypeID)
        self.fieldNames = notetype.fields.map(\.name)
        self.fields = template.fields
    }

    // MARK: - Editing

    func updateField(at index: Int, text: String) {
        guard fields.indices.contains(index) else { return }
        fields[index] = text
    }

    func updateTags(_ tags: String) {
        self.tags = tags
    }

    var canAdd: Bool {
        template != nil && validationMessage == nil
    }

    var validationMessage: String? {
        guard template != nil else { return "No note template loaded." }
        if fields.count != fieldNames.count {
            return "This note has \(fields.count) fields but the notetype expects \(fieldNames.count)."
        }
        let first = fields.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if first.isEmpty {
            return "\(fieldNames.first ?? "The first field") can't be empty — it would create a note with no cards."
        }
        return nil
    }

    // MARK: - Adding

    func add() async throws {
        guard var template else {
            throw LiteError.engine("No note template loaded.")
        }
        if let message = validationMessage {
            throw LiteError.engine(message)
        }
        guard decks.indices.contains(selectedDeckIndex) else {
            throw LiteError.engine("No deck selected.")
        }
        template.fields = fields
        template.tags = NoteDraft.normalizedTags(tags)
            .split(separator: " ")
            .map(String.init)
        try await services.noteEditing.addNote(
            template,
            to: decks[selectedDeckIndex].id
        )
    }
}
