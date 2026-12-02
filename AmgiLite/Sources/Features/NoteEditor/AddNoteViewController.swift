import AnkiKit
import UIKit

/// Modal add-note screen: pick a notetype and deck, fill the fields (HTML source,
/// same editor as the note editor) and tags, then add. Presented by Browse's
/// "+" bar button.
///
/// The engine discards the new note's id (E17), so the flow just dismisses and
/// lets the browse list re-run its search; it does not promise to jump to the
/// new note.
@MainActor
final class AddNoteViewController: UIViewController {
    private enum Section: Hashable {
        case details
        case fields
        case tags
        case footnote
    }

    private enum Item: Hashable {
        case notetype
        case deck
        case field(index: Int)
        case tags
        case footnote
    }

    private let viewModel: AddNoteViewModel

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!
    private var addItem: UIBarButtonItem?
    private var progressView: BlockingProgressView?
    private var keyboardAvoider: KeyboardAvoider?
    private let loadingView = LoadingStateView(message: "Loading note types…")
    private var errorView: ErrorStateView?

    /// Called after a successful add; the browse list re-runs its search.
    var onAdded: (() -> Void)?

    init(services: LiteServices, session: CollectionSession) {
        self.viewModel = AddNoteViewModel(services: services, session: session)
        super.init(nibName: nil, bundle: nil)
        title = "New Note"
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
        setUpStateViews()
        keyboardAvoider = KeyboardAvoider(rootView: view, scrollView: collectionView)

        viewModel.onStateChange = { [weak self] state in
            self?.apply(state)
        }
        viewModel.load()
    }

    // MARK: - Setup

    private func setUpNavigationItems() {
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .cancel,
            target: self,
            action: #selector(cancelTapped)
        )
        let add = UIBarButtonItem(
            title: "Add",
            style: .done,
            target: self,
            action: #selector(addTapped)
        )
        add.isEnabled = false
        navigationItem.rightBarButtonItem = add
        addItem = add
    }

    private func setUpCollectionView() {
        var listConfiguration = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
        listConfiguration.backgroundColor = AmgiColor.background
        let layout = UICollectionViewCompositionalLayout { _, environment in
            NSCollectionLayoutSection.list(using: listConfiguration, layoutEnvironment: environment)
        }

        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .clear
        collectionView.accessibilityLabel = "New note form"
        view.addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        let menuRegistration = UICollectionView.CellRegistration<AmgiMenuRowCell, Item> {
            [weak self] cell, _, item in
            guard let self else { return }
            switch item {
            case .notetype:
                cell.configure(
                    title: "Note Type",
                    options: self.viewModel.notetypes.enumerated().map { index, notetype in
                        AmgiMenuOption(
                            title: notetype.name,
                            isSelected: index == self.viewModel.selectedNotetypeIndex
                        )
                    },
                    accessibilityValue: self.viewModel.selectedNotetypeName
                ) { [weak self] index in
                    self?.changeNotetype(to: index)
                }
            case .deck:
                cell.configure(
                    title: "Deck",
                    options: self.viewModel.decks.enumerated().map { index, deck in
                        AmgiMenuOption(
                            title: deck.fullName,
                            isSelected: index == self.viewModel.selectedDeckIndex
                        )
                    },
                    accessibilityValue: self.viewModel.selectedDeckName
                ) { [weak self] index in
                    self?.viewModel.selectDeck(at: index)
                    self?.applySnapshot(animated: false)
                }
            default:
                break
            }
        }

        let fieldRegistration = UICollectionView.CellRegistration<AddNoteFieldCell, Int> {
            [weak self] cell, _, index in
            guard let self else { return }
            cell.configure(
                name: self.viewModel.fieldName(at: index),
                text: self.viewModel.fields[safe: index] ?? ""
            ) { [weak self] text in
                guard let self else { return }
                self.viewModel.updateField(at: index, text: text)
                self.refreshAddItem()
                // The field view grows with its text; re-measure the cell.
                self.collectionView.performBatchUpdates(nil)
            }
        }

        let tagsRegistration = UICollectionView.CellRegistration<AmgiTextRowCell, Int> {
            [weak self] cell, _, _ in
            guard let self else { return }
            cell.configure(
                title: "Tags",
                secondary: "Separate tags with spaces.",
                text: self.viewModel.tags,
                placeholder: "tag1 tag2",
                onChange: { [weak self] text in
                    self?.viewModel.updateTags(text)
                    self?.refreshAddItem()
                }
            ) { _ in }
        }

        let footnoteRegistration = UICollectionView.CellRegistration<AmgiInfoRowCell, Int> {
            cell, _, _ in
            cell.configure(
                message: """
                Fields are saved as HTML source and rendered with Anki's rules. \
                The note is added to the selected deck; matching cards appear in \
                review as they become due.
                """
            )
        }

        dataSource = UICollectionViewDiffableDataSource<Section, Item>(
            collectionView: collectionView
        ) { [weak self] collectionView, indexPath, item in
            guard let self else { return nil }
            switch item {
            case .notetype, .deck:
                return collectionView.dequeueConfiguredReusableCell(
                    using: menuRegistration,
                    for: indexPath,
                    item: item
                )
            case .field(let index):
                return collectionView.dequeueConfiguredReusableCell(
                    using: fieldRegistration,
                    for: indexPath,
                    item: index
                )
            case .tags:
                return collectionView.dequeueConfiguredReusableCell(
                    using: tagsRegistration,
                    for: indexPath,
                    item: 0
                )
            case .footnote:
                return collectionView.dequeueConfiguredReusableCell(
                    using: footnoteRegistration,
                    for: indexPath,
                    item: 0
                )
            }
        }
    }

    private func setUpStateViews() {
        loadingView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(loadingView)
        NSLayoutConstraint.activate([
            loadingView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            loadingView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            loadingView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            loadingView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        loadingView.isHidden = true
    }

    // MARK: - Snapshot

    private func applySnapshot(animated: Bool) {
        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        snapshot.appendSections([.details, .fields, .tags, .footnote])
        snapshot.appendItems([.notetype, .deck], toSection: .details)
        snapshot.appendItems(
            viewModel.fields.indices.map { .field(index: $0) },
            toSection: .fields
        )
        snapshot.appendItems([.tags], toSection: .tags)
        snapshot.appendItems([.footnote], toSection: .footnote)
        dataSource.apply(snapshot, animatingDifferences: animated)
        refreshAddItem()
    }

    private func changeNotetype(to index: Int) {
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.viewModel.selectNotetype(at: index)
                self.applySnapshot(animated: false)
            } catch {
                Alerts.present(error: error, title: "Couldn't load note type", on: self)
            }
        }
    }

    private func refreshAddItem() {
        addItem?.isEnabled = viewModel.canAdd
    }

    // MARK: - State

    private func apply(_ state: AddNoteViewModel.State) {
        switch state {
        case .loading:
            loadingView.isHidden = false
            collectionView.isHidden = true

        case .content:
            loadingView.isHidden = true
            collectionView.isHidden = false
            errorView?.removeFromSuperview()
            errorView = nil
            applySnapshot(animated: false)

        case .error(let message):
            loadingView.isHidden = true
            collectionView.isHidden = true
            showError(message)
        }
    }

    private func showError(_ message: String) {
        errorView?.removeFromSuperview()
        let replacement = ErrorStateView(message: message, retry: { [weak self] in
            self?.viewModel.load()
        })
        replacement.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(replacement)
        NSLayoutConstraint.activate([
            replacement.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            replacement.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            replacement.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            replacement.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        errorView = replacement
    }

    // MARK: - Actions

    @objc private func cancelTapped() {
        dismiss(animated: true)
    }

    @objc private func addTapped() {
        guard viewModel.canAdd, progressView == nil else { return }
        view.endEditing(true)
        let overlay = BlockingProgressView.install(in: view, title: "Adding note")
        overlay.setCancelTitle(nil)
        progressView = overlay

        let onAdded = self.onAdded
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.viewModel.add()
                self.dismiss(animated: true) {
                    onAdded?()
                }
            } catch {
                self.progressView?.removeFromSuperview()
                self.progressView = nil
                Alerts.present(error: error, title: "Couldn't add note", on: self)
            }
        }
    }
}

/// Self-sizing list cell that hosts one `NoteFieldView`. The view is rebuilt on
/// configure (field count/name change), while in-place typing only updates the
/// draft and asks the list to re-measure.
final class AddNoteFieldCell: UICollectionViewListCell {
    private var fieldView: NoteFieldView?

    func configure(name: String, text: String, onChange: @escaping (String) -> Void) {
        fieldView?.removeFromSuperview()
        let view = NoteFieldView(index: 0, name: name, text: text)
        view.translatesAutoresizingMaskIntoConstraints = false
        view.onTextChange = onChange
        contentView.addSubview(view)
        contentView.directionalLayoutMargins = NSDirectionalEdgeInsets(
            top: AmgiSpacing.sm,
            leading: AmgiSpacing.md + AmgiSpacing.xs,
            bottom: AmgiSpacing.sm,
            trailing: AmgiSpacing.md
        )
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: contentView.layoutMarginsGuide.topAnchor),
            view.bottomAnchor.constraint(equalTo: contentView.layoutMarginsGuide.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
        ])
        fieldView = view
    }
}
