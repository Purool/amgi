import AnkiKit
import UIKit

/// Per-field display options: font name/size, sticky and right-to-left. Pushed
/// from the field manager; edits a copy and hands it back on Done.
@MainActor
final class NotetypeFieldOptionsViewController: UIViewController {
    private enum Section: Hashable {
        case format
        case behavior
        case footnote
    }

    private enum Item: Hashable {
        case fontName
        case fontSize
        case sticky
        case rtl
        case footnote
    }

    private var field: Notetype.Field
    private let fieldName: String
    private let onApply: (Notetype.Field) -> Void

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!

    init(field: Notetype.Field, fieldName: String, onApply: @escaping (Notetype.Field) -> Void) {
        self.field = field
        self.fieldName = fieldName
        self.onApply = onApply
        super.init(nibName: nil, bundle: nil)
        title = "Field Options"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AmgiColor.background
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .done,
            target: self,
            action: #selector(doneTapped)
        )
        setUpCollectionView()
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
        collectionView.accessibilityLabel = "Field options"
        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        let textRegistration = UICollectionView.CellRegistration<AmgiTextRowCell, Item> {
            [weak self] cell, _, item in
            guard let self else { return }
            switch item {
            case .fontName:
                cell.configure(
                    title: "Font",
                    secondary: "Leave empty to use the notetype's font.",
                    text: self.field.config.fontName,
                    placeholder: "Default"
                ) { [weak self] text in
                    self?.field.config.fontName = text.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            default:
                break
            }
        }

        let stepperRegistration = UICollectionView.CellRegistration<AmgiStepperRowCell, Item> {
            [weak self] cell, _, item in
            guard let self else { return }
            switch item {
            case .fontSize:
                cell.configure(
                    title: "Size",
                    secondary: "0 means the theme's default size.",
                    value: Double(self.field.config.fontSize),
                    range: 0...200,
                    display: { value in
                        value <= 0 ? "Default" : "\(Int(value)) pt"
                    },
                    accessibleValue: self.field.config.fontSize <= 0
                        ? "Default size"
                        : "\(self.field.config.fontSize) points"
                ) { [weak self] value in
                    self?.field.config.fontSize = Int(value)
                }
            default:
                break
            }
        }

        let switchRegistration = UICollectionView.CellRegistration<AmgiSwitchRowCell, Item> {
            [weak self] cell, _, item in
            guard let self else { return }
            switch item {
            case .sticky:
                cell.configure(
                    title: "Sticky",
                    secondary: "Keeps the field's text when a new note is added.",
                    isOn: self.field.config.sticky
                ) { [weak self] isOn in
                    self?.field.config.sticky = isOn
                }
            case .rtl:
                cell.configure(
                    title: "Right-to-left",
                    secondary: "Renders this field's text right-to-left.",
                    isOn: self.field.config.rtl
                ) { [weak self] isOn in
                    self?.field.config.rtl = isOn
                }
            default:
                break
            }
        }

        let footnoteRegistration = UICollectionView.CellRegistration<AmgiInfoRowCell, Int> {
            cell, _, _ in
            cell.configure(
                message: """
                These options only change how “\(self.fieldName)” is displayed. \
                They do not change the field's text or its position, so they \
                don't force a full sync.
                """
            )
        }

        dataSource = UICollectionViewDiffableDataSource<Section, Item>(
            collectionView: collectionView
        ) { collectionView, indexPath, item in
            switch item {
            case .fontName:
                return collectionView.dequeueConfiguredReusableCell(
                    using: textRegistration,
                    for: indexPath,
                    item: item
                )
            case .fontSize:
                return collectionView.dequeueConfiguredReusableCell(
                    using: stepperRegistration,
                    for: indexPath,
                    item: item
                )
            case .sticky, .rtl:
                return collectionView.dequeueConfiguredReusableCell(
                    using: switchRegistration,
                    for: indexPath,
                    item: item
                )
            case .footnote:
                return collectionView.dequeueConfiguredReusableCell(
                    using: footnoteRegistration,
                    for: indexPath,
                    item: 0
                )
            }
        }

        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        snapshot.appendSections([.format, .behavior, .footnote])
        snapshot.appendItems([.fontName, .fontSize], toSection: .format)
        snapshot.appendItems([.sticky, .rtl], toSection: .behavior)
        snapshot.appendItems([.footnote], toSection: .footnote)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    @objc private func doneTapped() {
        view.endEditing(true)
        let edited = field
        navigationController?.popViewController(animated: true)
        onApply(edited)
    }
}
