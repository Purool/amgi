import AnkiKit
import UIKit

/// The note-type list: every notetype with its note count, pushes the template
/// editor. Also owns note-type lifecycle — create (from a stock Basic/Cloze
/// copy), duplicate and delete. Entry point is the Settings screen's
/// Collection section.
///
/// Deleting a note type removes every note and card based on it and forces a
/// full sync, so it is confirmed with the real note count and never offered for
/// the last remaining type.
@MainActor
final class NotetypeListViewController: UIViewController {
    private enum Section {
        case notetypes
    }

    private let services: LiteServices
    private let session: CollectionSession
    private let router: Router

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, NotetypeID>!
    private var entries: [NotetypeUsage] = []

    private let loadingView = LoadingStateView(message: "Loading note types…")
    private var errorView: ErrorStateView?
    private var emptyView: EmptyStateView?
    private var progressView: BlockingProgressView?

    init(services: LiteServices, session: CollectionSession, router: Router) {
        self.services = services
        self.session = session
        self.router = router
        super.init(nibName: nil, bundle: nil)
        title = "Note Types"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AmgiColor.background
        setUpCollectionView()
        setUpStateViews()
        setUpNavigationItems()
        load()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // Template edits change names; a quiet refresh keeps the list honest.
        if !entries.isEmpty {
            load(showLoadingOverlay: false)
        }
    }

    // MARK: - Setup

    private func setUpNavigationItems() {
        let add = UIBarButtonItem(
            barButtonSystemItem: .add,
            target: self,
            action: #selector(addTapped)
        )
        add.accessibilityLabel = "Add note type"
        navigationItem.rightBarButtonItem = add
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
        collectionView.delegate = self
        view.addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        let registration = UICollectionView.CellRegistration<UICollectionViewListCell, NotetypeID> {
            [weak self] cell, _, id in
            guard let entry = self?.entries.first(where: { $0.id == id }) else { return }
            var content = cell.defaultContentConfiguration()
            content.text = entry.name
            content.textProperties.font = AmgiTypography.body
            content.textProperties.color = AmgiColor.textPrimary
            content.textProperties.adjustsFontForContentSizeCategory = true
            content.secondaryText = Self.noteCountText(entry.noteCount)
            content.secondaryTextProperties.font = AmgiTypography.caption
            content.secondaryTextProperties.color = AmgiColor.textSecondary
            content.secondaryTextProperties.adjustsFontForContentSizeCategory = true
            cell.contentConfiguration = content
            cell.accessories = [.disclosureIndicator()]
        }

        dataSource = UICollectionViewDiffableDataSource<Section, NotetypeID>(
            collectionView: collectionView
        ) { collectionView, indexPath, id in
            collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: id)
        }
    }

    private static func noteCountText(_ count: Int) -> String {
        count == 1 ? "1 note" : "\(count) notes"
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

    // MARK: - Loading

    private func load(showLoadingOverlay: Bool = true) {
        if showLoadingOverlay {
            loadingView.isHidden = false
            collectionView.isHidden = true
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.session.ensureOpen()
                let usage = try await self.services.notetypes.usage()
                self.entries = usage.sorted {
                    $0.name.localizedStandardCompare($1.name) == .orderedAscending
                }
                self.loadingView.isHidden = true
                self.clearStateOverlays()
                self.collectionView.isHidden = false
                self.applySnapshot()

                if self.entries.isEmpty {
                    self.showEmpty()
                }
            } catch {
                self.loadingView.isHidden = true
                self.showError(ErrorMessages.text(for: error))
            }
        }
    }

    private func applySnapshot() {
        var snapshot = NSDiffableDataSourceSnapshot<Section, NotetypeID>()
        snapshot.appendSections([.notetypes])
        snapshot.appendItems(entries.map(\.id))
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    private func clearStateOverlays() {
        emptyView?.removeFromSuperview()
        emptyView = nil
        errorView?.removeFromSuperview()
        errorView = nil
    }

    private func showEmpty() {
        collectionView.isHidden = true
        let view = EmptyStateView(
            symbol: "square.stack.3d.up",
            title: "No note types",
            message: "This collection has no note types to edit."
        )
        pin(view)
        emptyView = view
    }

    private func showError(_ message: String) {
        clearStateOverlays()
        let replacement = ErrorStateView(message: message, retry: { [weak self] in
            self?.load()
        })
        pin(replacement)
        errorView = replacement
    }

    private func pin(_ view: UIView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        self.view.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.topAnchor),
            view.bottomAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
        ])
    }

    // MARK: - Creating / duplicating

    @objc private func addTapped() {
        let alert = UIAlertController(
            title: "Add Note Type",
            message: "A new note type starts from a copy of the stock Basic or Cloze type.",
            preferredStyle: .actionSheet
        )
        alert.addAction(UIAlertAction(title: "Basic", style: .default) { [weak self] _ in
            self?.startAdd(kind: .normal)
        })
        alert.addAction(UIAlertAction(title: "Cloze", style: .default) { [weak self] _ in
            self?.startAdd(kind: .cloze)
        })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        // iPad / regular width would crash without a source view.
        alert.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItem
        present(alert, animated: true)
    }

    private func startAdd(kind: Notetype.Kind) {
        let stockName = kind == .cloze ? "Cloze" : "Basic"
        guard let stock = entries.first(where: { $0.name == stockName }) else {
            Alerts.present(
                "This collection has no “\(stockName)” note type to copy.",
                title: "Can't add note type",
                on: self
            )
            return
        }

        Task { [weak self] in
            guard let self else { return }
            do {
                let source = try await self.services.notetypes.notetype(id: stock.id)
                let defaultName = NotetypeCatalog.uniqueName(
                    kind == .cloze ? "Cloze" : "Note Type",
                    existing: self.entries.map(\.name)
                )
                guard let requested = await self.askForName(
                    title: "New \(stockName) Note Type",
                    message: "Copies \(stockName)'s fields and card templates.",
                    defaultValue: defaultName
                ) else { return }
                try await self.create(from: source, requestedName: requested)
            } catch {
                Alerts.present(error: error, title: "Couldn't add note type", on: self)
            }
        }
    }

    private func duplicate(_ usage: NotetypeUsage) {
        Task { [weak self] in
            guard let self else { return }
            do {
                let source = try await self.services.notetypes.notetype(id: usage.id)
                let name = NotetypeCatalog.uniqueName(
                    "\(source.name) copy",
                    existing: self.entries.map(\.name)
                )
                try await self.create(from: source, requestedName: name)
            } catch {
                Alerts.present(error: error, title: "Couldn't duplicate note type", on: self)
            }
        }
    }

    private func create(from source: Notetype, requestedName: String) async throws {
        let name = NotetypeCatalog.uniqueName(
            requestedName,
            existing: entries.map(\.name)
        )
        let copy = NotetypeCatalog.copy(of: source, named: name)
        showProgress(title: "Creating note type")
        defer { dismissProgress() }
        let newID = try await services.notetypes.add(copy)
        load(showLoadingOverlay: false)
        router.push(
            .templateEditor(notetypeID: newID, initialTemplate: 0, previewNoteID: nil),
            from: self
        )
    }

    /// Name prompt that awaits its result. Returns `nil` on cancel.
    private func askForName(
        title: String,
        message: String,
        defaultValue: String
    ) async -> String? {
        await withCheckedContinuation { continuation in
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            alert.addTextField { textField in
                textField.text = defaultValue
                textField.placeholder = "Note type name"
                textField.autocapitalizationType = .words
                textField.clearButtonMode = .whileEditing
                textField.accessibilityLabel = "Note type name"
            }
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in
                continuation.resume(returning: nil)
            })
            alert.addAction(UIAlertAction(title: "Create", style: .default) { [weak alert] _ in
                continuation.resume(returning: alert?.textFields?.first?.text ?? defaultValue)
            })
            present(alert, animated: true)
        }
    }

    // MARK: - Deleting

    private func confirmDelete(_ usage: NotetypeUsage) {
        guard entries.count > 1 else {
            Alerts.present(
                "A collection needs at least one note type, so the last one can't be deleted.",
                title: "Can't delete note type",
                on: self
            )
            return
        }

        let notes = Self.noteCountText(usage.noteCount)
        let alert = UIAlertController(
            title: "Delete “\(usage.name)”?",
            message: """
            This deletes the note type, its \(notes) and their cards. It also \
            makes the next sync a full sync. This can't be undone.
            """,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in
            self?.delete(usage)
        })
        present(alert, animated: true)
    }

    private func delete(_ usage: NotetypeUsage) {
        Task { [weak self] in
            guard let self else { return }
            self.showProgress(title: "Deleting note type")
            defer { self.dismissProgress() }
            do {
                try await self.services.notetypes.remove(id: usage.id)
                self.load(showLoadingOverlay: false)
            } catch {
                Alerts.present(error: error, title: "Couldn't delete note type", on: self)
            }
        }
    }

    // MARK: - Progress

    private func showProgress(title: String) {
        guard progressView == nil else { return }
        let overlay = BlockingProgressView.install(in: view, title: title)
        overlay.setCancelTitle(nil)
        progressView = overlay
    }

    private func dismissProgress() {
        progressView?.removeFromSuperview()
        progressView = nil
    }
}

// MARK: - Selection + context menu

extension NotetypeListViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard let id = dataSource.itemIdentifier(for: indexPath) else { return }
        router.push(
            .templateEditor(notetypeID: id, initialTemplate: 0, previewNoteID: nil),
            from: self
        )
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard
            let id = dataSource.itemIdentifier(for: indexPath),
            let usage = entries.first(where: { $0.id == id })
        else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) {
            [weak self] _ in
            guard let self else { return nil }
            return UIMenu(children: [
                UIAction(
                    title: "Duplicate",
                    image: UIImage(systemName: "plus.square.on.square")
                ) { _ in self.duplicate(usage) },
                UIAction(
                    title: "Delete",
                    image: UIImage(systemName: "trash"),
                    attributes: .destructive
                ) { _ in self.confirmDelete(usage) },
            ])
        }
    }
}
