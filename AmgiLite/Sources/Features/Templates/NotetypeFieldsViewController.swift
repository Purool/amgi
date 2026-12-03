import AnkiKit
import UIKit

/// Field manager for one notetype: add, rename, delete and reorder fields, plus
/// per-field display options. Presented modally from the template editor and
/// kept on a copy of `NotetypeDraft`; `Done` hands the edited draft back, so a
/// cancelled visit never touches the editor's draft.
///
/// Adding, removing and reordering fields makes the next sync a full sync (E2);
/// deleting a field also discards that field's text in every note. Both are
/// called out here and confirmed before they happen.
@MainActor
final class NotetypeFieldsViewController: UIViewController {
    private enum Section: Hashable {
        case fields
        case footnote
    }

    private enum Item: Hashable {
        case field(index: Int)
        case footnote
    }

    private var draft: NotetypeDraft
    private let onApply: (NotetypeDraft) -> Void

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!

    init(draft: NotetypeDraft, onApply: @escaping (NotetypeDraft) -> Void) {
        self.draft = draft
        self.onApply = onApply
        super.init(nibName: nil, bundle: nil)
        title = "Fields"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AmgiColor.background
        setUpNavigationItems()
        setUpCollectionView()
        applySnapshot(animated: false)
    }

    // MARK: - Setup

    private func setUpNavigationItems() {
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .cancel,
            target: self,
            action: #selector(cancelTapped)
        )
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .done,
            target: self,
            action: #selector(doneTapped)
        )
        let add = UIBarButtonItem(
            barButtonSystemItem: .add,
            target: self,
            action: #selector(addTapped)
        )
        add.accessibilityLabel = "Add field"
        navigationItem.rightBarButtonItems = [navigationItem.rightBarButtonItem, add].compactMap { $0 }
    }

    private func setUpCollectionView() {
        var listConfiguration = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
        listConfiguration.backgroundColor = AmgiColor.background
        listConfiguration.showsSeparators = true
        let layout = UICollectionViewCompositionalLayout { _, environment in
            NSCollectionLayoutSection.list(using: listConfiguration, layoutEnvironment: environment)
        }

        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .clear
        collectionView.accessibilityLabel = "Fields"
        collectionView.delegate = self
        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        let fieldRegistration = UICollectionView.CellRegistration<UICollectionViewListCell, Int> {
            [weak self] cell, _, index in
            guard let self, self.draft.notetype.fields.indices.contains(index) else { return }
            let field = self.draft.notetype.fields[index]
            var content = cell.defaultContentConfiguration()
            content.text = field.name
            content.textProperties.font = AmgiTypography.body
            content.textProperties.color = AmgiColor.textPrimary
            content.textProperties.adjustsFontForContentSizeCategory = true
            content.secondaryText = self.fieldSummary(field)
            content.secondaryTextProperties.font = AmgiTypography.caption
            content.secondaryTextProperties.color = AmgiColor.textSecondary
            content.secondaryTextProperties.adjustsFontForContentSizeCategory = true
            cell.contentConfiguration = content
            cell.accessories = [.disclosureIndicator()]
            cell.accessibilityLabel = field.name
            cell.accessibilityHint = "Opens field options"
        }

        let footnoteRegistration = UICollectionView.CellRegistration<AmgiInfoRowCell, Int> {
            [weak self] cell, _, _ in
            guard let self else { return }
            cell.configure(
                message: """
                Adding, removing or reordering fields makes the next collection \
                sync a full sync. Deleting a field also discards its content in \
                every note that uses this notetype.
                """,
                tone: .warning
            )
        }

        dataSource = UICollectionViewDiffableDataSource<Section, Item>(
            collectionView: collectionView
        ) { [weak self] collectionView, indexPath, item in
            guard let self else { return nil }
            switch item {
            case .field(let index):
                return collectionView.dequeueConfiguredReusableCell(
                    using: fieldRegistration,
                    for: indexPath,
                    item: index
                )
            case .footnote:
                return collectionView.dequeueConfiguredReusableCell(
                    using: footnoteRegistration,
                    for: indexPath,
                    item: 0
                )
            }
        }

        // iOS 14 diffable list reordering: drag a row and write the move back
        // into the draft before re-snapshotting.
        dataSource.reorderingHandlers.canReorderItem = { item in
            if case .field = item { return true }
            return false
        }
        dataSource.reorderingHandlers.didReorder = { [weak self] transaction in
            guard let self else { return }
            // Items carry their original field indices; the final snapshot's
            // order is the new field order.
            let order = transaction.finalSnapshot.itemIdentifiers.compactMap { item -> Int? in
                guard case .field(let index) = item else { return nil }
                return index
            }
            self.draft.reorderFields(byOriginalIndices: order)
            self.applySnapshot(animated: true)
        }
    }

    private func fieldSummary(_ field: Notetype.Field) -> String {
        var parts: [String] = []
        if !field.config.fontName.isEmpty {
            parts.append(field.config.fontName)
        }
        parts.append(field.config.fontSize > 0 ? "\(field.config.fontSize) pt" : "Default size")
        if field.config.sticky { parts.append("Sticky") }
        if field.config.rtl { parts.append("RTL") }
        return parts.joined(separator: " · ")
    }

    // MARK: - Snapshot

    /// `reloading` forces the visible rows to re-read the draft. Diffable
    /// snapshots treat an item identifier as unchanged, so a rename or a
    /// field-option edit would otherwise leave the old text on screen.
    private func applySnapshot(animated: Bool, reloading: Bool = false) {
        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        snapshot.appendSections([.fields, .footnote])
        snapshot.appendItems(
            draft.notetype.fields.indices.map { .field(index: $0) },
            toSection: .fields
        )
        snapshot.appendItems([.footnote], toSection: .footnote)
        if reloading {
            snapshot.reloadItems(snapshot.itemIdentifiers)
        }
        dataSource.apply(snapshot, animatingDifferences: animated)
    }

    // MARK: - Actions

    @objc private func cancelTapped() {
        dismiss(animated: true)
    }

    @objc private func doneTapped() {
        let edited = draft
        dismiss(animated: true) { [onApply] in
            onApply(edited)
        }
    }

    @objc private func addTapped() {
        promptForName(
            title: "Add Field",
            message: "The field is appended at the end of the field list.",
            initialText: ""
        ) { [weak self] name in
            guard let self else { return }
            self.draft.appendField(named: name)
            self.applySnapshot(animated: true)
            self.collectionView.scrollToItem(
                at: IndexPath(item: self.draft.notetype.fields.count - 1, section: 0),
                at: .bottom,
                animated: true
            )
        }
    }

    private func renameField(at index: Int) {
        let existing = draft.fieldNames
        let current = existing.indices.contains(index) ? existing[index] : ""
        promptForName(
            title: "Rename Field",
            message: "Template references are updated for you; the engine keeps the field's position.",
            initialText: current
        ) { [weak self] name in
            guard let self else { return }
            self.draft.renameField(at: index, to: name)
            self.applySnapshot(animated: true, reloading: true)
        }
    }

    private func deleteField(at index: Int) {
        guard draft.notetype.fields.indices.contains(index) else { return }
        guard draft.notetype.fields.count > 1 else {
            Alerts.present(
                "A note type needs at least one field, so the last one can't be deleted.",
                title: "Can't delete field",
                on: self
            )
            return
        }
        let name = draft.notetype.fields[index].name
        let alert = UIAlertController(
            title: "Delete field “\(name)”?",
            message: """
            The field's content is removed from every note that uses this \
            notetype, and the next sync becomes a full sync. This can't be undone.
            """,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.draft.removeField(at: index)
            self.applySnapshot(animated: true)
        })
        present(alert, animated: true)
    }

    /// One text-field alert for add/rename; validates through
    /// `NotetypeCatalog.fieldNameError` before calling `onCommit`.
    private func promptForName(
        title: String,
        message: String,
        initialText: String,
        onCommit: @escaping (String) -> Void
    ) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addTextField { textField in
            textField.text = initialText
            textField.placeholder = "Field name"
            textField.autocapitalizationType = .words
            textField.autocorrectionType = .no
            textField.clearButtonMode = .whileEditing
            textField.accessibilityLabel = "Field name"
        }
        let isRename = !initialText.isEmpty
        let existing = draft.fieldNames
        let editingIndex = isRename ? existing.firstIndex(of: initialText) : nil

        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: isRename ? "Rename" : "Add", style: .default) {
            [weak self, weak alert] _ in
            guard let self, let alert else { return }
            let raw = alert.textFields?.first?.text ?? ""
            if let error = NotetypeCatalog.fieldNameError(
                raw,
                existing: existing,
                excludingIndex: editingIndex
            ) {
                // Re-present with the same copy so the input isn't lost. The
                // text-field alert is still dismissing, hence the async hop.
                DispatchQueue.main.async {
                    self.presentValidationError(error, title: title, retry: {
                        self.promptForName(
                            title: title,
                            message: message,
                            initialText: raw,
                            onCommit: onCommit
                        )
                    })
                }
                return
            }
            onCommit(NotetypeCatalog.sanitizedFieldName(raw))
        })
        present(alert, animated: true)
    }

    private func presentValidationError(
        _ message: String,
        title: String,
        retry: @escaping () -> Void
    ) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in retry() })
        present(alert, animated: true)
    }

    private func showFieldOptions(at index: Int) {
        guard draft.notetype.fields.indices.contains(index) else { return }
        let field = draft.notetype.fields[index]
        let options = NotetypeFieldOptionsViewController(field: field, fieldName: field.name) {
            [weak self] edited in
            guard let self else { return }
            self.draft.updateField(at: index) { $0 = edited }
            self.applySnapshot(animated: false, reloading: true)
        }
        navigationController?.pushViewController(options, animated: true)
    }
}

// MARK: - Selection + swipe + context menu

extension NotetypeFieldsViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard case .field(let index)? = dataSource.itemIdentifier(for: indexPath) else { return }
        showFieldOptions(at: index)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        trailingSwipeActionsConfigurationForItemAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        guard case .field(let index)? = dataSource.itemIdentifier(for: indexPath) else { return nil }

        let delete = UIContextualAction(style: .destructive, title: "Delete") {
            [weak self] _, _, completion in
            self?.deleteField(at: index)
            completion(true)
        }
        let rename = UIContextualAction(style: .normal, title: "Rename") {
            [weak self] _, _, completion in
            self?.renameField(at: index)
            completion(true)
        }
        rename.backgroundColor = AmgiColor.accent
        return UISwipeActionsConfiguration(actions: [delete, rename])
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard case .field(let index)? = dataSource.itemIdentifier(for: indexPath) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) {
            [weak self] _ in
            guard let self else { return nil }
            return UIMenu(children: [
                UIAction(
                    title: "Rename",
                    image: UIImage(systemName: "pencil")
                ) { _ in self.renameField(at: index) },
                UIAction(
                    title: "Delete",
                    image: UIImage(systemName: "trash"),
                    attributes: .destructive
                ) { _ in self.deleteField(at: index) },
            ])
        }
    }
}
