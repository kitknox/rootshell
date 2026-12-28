//
//  PaneImageGrid.swift
//  rootshell
//
//  Every image of a pane's agent as thumbnails, by day, oldest first and
//  opened at the end, where the newest are. Pictures come as they are scrolled
//  to. Everything is sized from the room there is, not from the device.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import UIKit

@MainActor
final class PaneImageGrid: UIViewController, UICollectionViewDelegate {
    private let previews: PaneImagePreviews
    private let onOpen: (UUID) -> Void
    private let titleView = PaneImageTitleView()
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Date, UUID>!
    /// What the last layout was made for.
    private var room: Room?
    /// The image in the middle of the view, or nil at the end.
    private var place: UUID?
    private var appearing: Set<UUID> = []
    /// Where the arrow keys are; shown once one was pressed.
    private var cursor: UUID?

    private struct Room: Equatable {
        let size: CGSize
        let insets: UIEdgeInsets
        let textSize: UIContentSizeCategory
    }

    init(previews: PaneImagePreviews, onOpen: @escaping (UUID) -> Void) {
        self.previews = previews
        self.onOpen = onOpen
        super.init(nibName: nil, bundle: nil)
        navigationItem.titleView = titleView
        navigationItem.backButtonDisplayMode = .minimal
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.gallery?.close() })
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var gallery: PaneImageGallery? { navigationController as? PaneImageGallery }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: UICollectionViewCompositionalLayout { [weak self] section, environment in
            self?.section(section, in: environment)
        })
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceVertical = true
        collectionView.allowsFocus = false
        collectionView.delegate = self
        view.addSubview(collectionView)

        let cells = UICollectionView.CellRegistration<PaneImageCell, UUID> { [weak self] cell, _, id in self?.configure(cell, id) }
        let headers = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] header, _, path in
            guard let day = self?.dataSource.sectionIdentifier(for: path.section) else { return }
            var content = UIListContentConfiguration.header()
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.doesRelativeDateFormatting = true
            content.text = formatter.string(from: day)
            header.contentConfiguration = content
            header.backgroundConfiguration = .clear()
        }
        dataSource = .init(collectionView: collectionView) { view, path, id in
            view.dequeueConfiguredReusableCell(using: cells, for: path, item: id)
        }
        dataSource.supplementaryViewProvider = { view, _, path in view.dequeueConfiguredReusableSupplementary(using: headers, for: path) }
        apply(animated: false)
    }

    // MARK: - Layout

    /// As many columns as fit pictures of a useful size, larger where there is
    /// more room or the text is large, and never fewer than two.
    private static func columns(in width: CGFloat, spacing: CGFloat, traits: UITraitCollection) -> Int {
        var side: CGFloat = width < 500 ? 104 : width < 900 ? 140 : 176
        if traits.preferredContentSizeCategory.isAccessibilityCategory { side *= 1.5 }
        return max(2, Int((width + spacing) / (side + spacing)))
    }

    private func section(_ index: Int, in environment: NSCollectionLayoutEnvironment) -> NSCollectionLayoutSection {
        let traits = environment.traitCollection
        let available = environment.container.effectiveContentSize.width
        let margin: CGFloat = available < 500 ? 14 : 20, spacing: CGFloat = available < 500 ? 10 : 16
        let width = max(1, available - 2 * margin)
        let columns = Self.columns(in: width, spacing: spacing, traits: traits)
        let side = ((width - CGFloat(columns - 1) * spacing) / CGFloat(columns)).rounded(.down)
        let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .absolute(max(1, side)), heightDimension: .fractionalHeight(1)))
        let group = NSCollectionLayoutGroup.horizontal(
            layoutSize: .init(
                widthDimension: .fractionalWidth(1), heightDimension: .absolute(max(1, side) + PaneImageCell.captionHeight(for: traits))),
            repeatingSubitem: item, count: columns)
        group.interItemSpacing = .fixed(spacing)
        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = spacing
        section.contentInsets = .init(top: 8, leading: margin, bottom: 16, trailing: margin)
        if dataSource.map({ $0.snapshot().numberOfSections > 1 }) ?? false {
            section.boundarySupplementaryItems = [NSCollectionLayoutBoundarySupplementaryItem(
                layoutSize: .init(
                    widthDimension: .fractionalWidth(1),
                    // Known, not estimated, so that the end is where it is said to be.
                    heightDimension: .absolute(ceil(UIFont.preferredFont(forTextStyle: .headline, compatibleWith: traits).lineHeight) + 16)),
                elementKind: UICollectionView.elementKindSectionHeader, alignment: .top)]
        }
        return section
    }

    /// Rotating, resizing, folding and larger text keep the place: the end if
    /// it was there, else the image in the middle.
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let now = Room(size: view.bounds.size, insets: view.safeAreaInsets, textSize: traitCollection.preferredContentSizeCategory)
        guard now != room, view.bounds.width > 0 else { return }
        room = now
        collectionView.layoutIfNeeded()
        restorePlace(animated: false)
    }

    private var endOffset: CGFloat {
        let insets = collectionView.adjustedContentInset
        return max(-insets.top, collectionView.contentSize.height + insets.bottom - collectionView.bounds.height)
    }

    private func restorePlace(animated: Bool) {
        if let place, let path = dataSource.indexPath(for: place) {
            collectionView.scrollToItem(at: path, at: .centeredVertically, animated: animated)
        } else {
            collectionView.setContentOffset(CGPoint(x: 0, y: endOffset), animated: animated)
        }
    }

    private func notePlace() {
        let middle = CGPoint(x: collectionView.bounds.midX, y: collectionView.bounds.midY)
        guard collectionView.contentOffset.y < endOffset - 40 else {
            place = nil
            return
        }
        let nearest = collectionView.indexPathsForVisibleItems.compactMap { path in
            collectionView.layoutAttributesForItem(at: path).map { (path, hypot($0.center.x - middle.x, $0.center.y - middle.y)) }
        }.min { $0.1 < $1.1 }
        place = nearest.flatMap { dataSource.itemIdentifier(for: $0.0) }
    }

    /// Only the user's own scrolling moves the place.
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if scrollView.isTracking || scrollView.isDecelerating { notePlace() }
    }

    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) { notePlace() }

    /// Makes sure the image just looked at is in view.
    func reveal(_ id: UUID) {
        guard isViewLoaded, let path = dataSource.indexPath(for: id), !collectionView.indexPathsForVisibleItems.contains(path) else { return }
        place = id
        restorePlace(animated: false)
    }

    // MARK: - Contents

    private func apply(animated: Bool) {
        var snapshot = NSDiffableDataSourceSnapshot<Date, UUID>()
        for entry in previews.entries {
            // In log order, so a clock that went back doesn't open an old day again.
            let day = max(Calendar.current.startOfDay(for: entry.image.date), snapshot.sectionIdentifiers.last ?? .distantPast)
            if snapshot.sectionIdentifiers.last != day { snapshot.appendSections([day]) }
            snapshot.appendItems([entry.id])
        }
        dataSource.apply(snapshot, animatingDifferences: animated)
        titleView.set(
            String(localized: "Images", comment: "Title of the image gallery"), detail: previews.entries.count.formatted())
    }

    func historyChanged() {
        guard isViewLoaded else { return }
        if dataSource.snapshot().itemIdentifiers != previews.entries.map(\.id) {
            apply(animated: view.window != nil)
            // New images come at the end, and are followed from there.
            if place == nil {
                collectionView.layoutIfNeeded()
                restorePlace(animated: view.window != nil)
            }
        }
        for path in collectionView.indexPathsForVisibleItems {
            guard let cell = collectionView.cellForItem(at: path) as? PaneImageCell, let id = dataSource.itemIdentifier(for: path) else { continue }
            configure(cell, id)
        }
    }

    private func configure(_ cell: PaneImageCell, _ id: UUID) {
        guard let entry = previews.entry(id) else { return }
        cell.show(entry, from: previews, style: .grid, isCurrent: id == cursor)
    }

    // MARK: - Loading what is in view

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        noteAppearing(visibleIDs)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        previews.unwant(visibleIDs)
    }

    private var visibleIDs: [UUID] { collectionView.indexPathsForVisibleItems.compactMap(dataSource.itemIdentifier) }

    /// Cells come one by one; they are asked for together, newest first.
    private func noteAppearing(_ ids: [UUID]) {
        let isScheduled = !appearing.isEmpty
        appearing.formUnion(ids)
        guard !isScheduled, !appearing.isEmpty else { return }
        Task { [weak self] in
            await Task.yield()
            guard let self else { return }
            let ids = self.appearing
            self.appearing = []
            guard self.navigationController?.topViewController === self else { return }
            self.previews.onScreen = Set(self.visibleIDs)
            self.previews.want(self.previews.entries.reversed().map(\.id).filter(ids.contains))
        }
    }

    func collectionView(_ view: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt path: IndexPath) {
        if let id = dataSource.itemIdentifier(for: path) { noteAppearing([id]) }
    }

    func collectionView(_ view: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt path: IndexPath) {
        guard let id = dataSource.itemIdentifier(for: path) else { return }
        appearing.remove(id)
        previews.unwant([id])
    }

    func collectionView(_ view: UICollectionView, didSelectItemAt path: IndexPath) {
        view.deselectItem(at: path, animated: false)
        if let id = dataSource.itemIdentifier(for: path) { onOpen(id) }
    }

    func collectionView(
        _ view: UICollectionView, contextMenuConfigurationForItemsAt paths: [IndexPath], point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let path = paths.first, let id = dataSource.itemIdentifier(for: path), let entry = previews.entry(id) else { return nil }
        var actions: [UIAction] = []
        if let file = entry.file {
            actions.append(UIAction(title: String(localized: "Share…"), image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
                guard let self else { return }
                let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
                sheet.popoverPresentationController?.sourceView = self.collectionView.cellForItem(at: path) ?? self.view
                self.present(sheet, animated: true)
            })
        }
        if !entry.image.path.isEmpty {
            actions.append(UIAction(title: String(localized: "Copy Path"), image: UIImage(systemName: "doc.on.doc")) { _ in
                UIPasteboard.general.string = entry.image.path
            })
        }
        guard !actions.isEmpty else { return nil }
        return UIContextMenuConfiguration(actionProvider: { _ in UIMenu(children: actions) })
    }

    // MARK: - Keyboard

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        let commands = [
            UIKeyCommand(input: UIKeyCommand.inputLeftArrow, modifierFlags: [], action: #selector(moveCursor(_:))),
            UIKeyCommand(input: UIKeyCommand.inputRightArrow, modifierFlags: [], action: #selector(moveCursor(_:))),
            UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(moveCursor(_:))),
            UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(moveCursor(_:))),
            UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(openCursor)),
            UIKeyCommand(input: " ", modifierFlags: [], action: #selector(openCursor)),
            UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(closeFromKeyboard)),
        ]
        commands.forEach { $0.wantsPriorityOverSystemBehavior = true }
        return commands
    }

    @objc private func closeFromKeyboard() { gallery?.close() }

    @objc private func openCursor() {
        if let id = cursor ?? previews.entries.last?.id { onOpen(id) }
    }

    @objc private func moveCursor(_ command: UIKeyCommand) {
        let ids = previews.entries.map(\.id)
        guard let old = cursor.flatMap(ids.firstIndex) else { return setCursor(ids.last) }
        switch command.input {
        case UIKeyCommand.inputLeftArrow: setCursor(ids[max(0, old - 1)])
        case UIKeyCommand.inputRightArrow: setCursor(ids[min(ids.count - 1, old + 1)])
        default:
            // The nearest one in the next row, whatever its section.
            let step = command.input == UIKeyCommand.inputUpArrow ? -1 : 1
            func frame(_ index: Int) -> CGRect? {
                dataSource.indexPath(for: ids[index]).flatMap { collectionView.layoutAttributesForItem(at: $0)?.frame }
            }
            guard let from = frame(old) else { return }
            var best: (index: Int, distance: CGFloat)?, row: CGFloat?
            var index = old + step
            while ids.indices.contains(index), let to = frame(index) {
                defer { index += step }
                if abs(to.minY - from.minY) < 1 { continue }
                if let row, abs(to.minY - row) >= 1 { break }
                row = to.minY
                if best.map({ abs(to.midX - from.midX) < $0.distance }) ?? true { best = (index, abs(to.midX - from.midX)) }
            }
            if let best { setCursor(ids[best.index]) }
        }
    }

    private func setCursor(_ id: UUID?) {
        cursor = id
        historyChanged()
        guard let path = id.flatMap(dataSource.indexPath) else { return }
        guard !collectionView.bounds.inset(by: collectionView.adjustedContentInset).contains(collectionView.layoutAttributesForItem(at: path)?.frame ?? .null) else { return }
        place = id
        restorePlace(animated: false)
    }
}

/// A name over a smaller line.
final class PaneImageTitleView: UIStackView {
    private let nameLabel = UILabel()
    private let detailLabel = UILabel()

    init() {
        super.init(frame: .zero)
        nameLabel.font = .preferredFont(forTextStyle: .headline)
        nameLabel.lineBreakMode = .byTruncatingMiddle
        detailLabel.font = .preferredFont(forTextStyle: .caption1)
        detailLabel.textColor = .secondaryLabel
        for label in [nameLabel, detailLabel] {
            label.textAlignment = .center
            label.adjustsFontForContentSizeCategory = true
            label.maximumContentSizeCategory = .extraExtraLarge
            addArrangedSubview(label)
        }
        axis = .vertical
        isAccessibilityElement = true
        accessibilityTraits = .header
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func set(_ name: String, detail: String) {
        nameLabel.text = name
        detailLabel.text = detail
        accessibilityLabel = "\(name), \(detail)"
        sizeToFit()
    }
}

/// One thumbnail, in the grid or in the strip under a full-size image.
final class PaneImageCell: UICollectionViewCell {
    enum Style { case grid, strip }

    private let picture = UIImageView()
    private let symbol = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let nameLabel = UILabel()
    private let timeLabel = UILabel()
    private var shown: UUID?
    private var drawing: Task<Void, Never>?
    private var style = Style.grid

    override init(frame: CGRect) {
        super.init(frame: frame)
        picture.clipsToBounds = true
        picture.layer.cornerCurve = .continuous
        picture.backgroundColor = .secondarySystemBackground
        symbol.tintColor = .tertiaryLabel
        symbol.contentMode = .center
        spinner.hidesWhenStopped = true
        nameLabel.font = .preferredFont(forTextStyle: .caption1)
        nameLabel.lineBreakMode = .byTruncatingMiddle
        timeLabel.font = .preferredFont(forTextStyle: .caption2)
        timeLabel.textColor = .secondaryLabel
        for label in [nameLabel, timeLabel] {
            label.adjustsFontForContentSizeCategory = true
            label.textAlignment = .center
        }
        for view in [picture, symbol, spinner, nameLabel, timeLabel] { contentView.addSubview(view) }
        isAccessibilityElement = true
        accessibilityTraits = [.image, .button]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    static func captionHeight(for traits: UITraitCollection) -> CGFloat {
        ceil(UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits).lineHeight
            + UIFont.preferredFont(forTextStyle: .caption2, compatibleWith: traits).lineHeight) + 6
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = min(contentView.bounds.width, contentView.bounds.height)
        picture.frame = CGRect(x: (contentView.bounds.width - side) / 2, y: 0, width: side, height: side)
        picture.layer.cornerRadius = style == .grid ? 10 : 7
        symbol.frame = picture.frame
        spinner.center = CGPoint(x: picture.frame.midX, y: picture.frame.midY)
        let name = ceil(nameLabel.font.lineHeight), time = ceil(timeLabel.font.lineHeight)
        nameLabel.frame = CGRect(x: 0, y: side + 4, width: contentView.bounds.width, height: name)
        timeLabel.frame = CGRect(x: 0, y: side + 4 + name, width: contentView.bounds.width, height: time)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        drawing?.cancel()
        shown = nil
        picture.image = nil
    }

    func show(_ entry: PaneImageEntry, from previews: PaneImagePreviews, style: Style, isCurrent: Bool) {
        self.style = style
        // Whole in the grid, where a screenshot's shape helps to find it.
        picture.contentMode = style == .grid ? .scaleAspectFit : .scaleAspectFill
        nameLabel.isHidden = style == .strip
        timeLabel.isHidden = style == .strip
        nameLabel.text = entry.name
        timeLabel.text = entry.image.date.formatted(date: .omitted, time: .shortened)
        accessibilityLabel = [entry.name, timeLabel.text].compactMap(\.self).joined(separator: ", ")
        picture.layer.borderWidth = isCurrent ? 3 : 0
        picture.layer.borderColor = tintColor.resolvedColor(with: traitCollection).cgColor
        accessibilityTraits = isCurrent ? [.image, .button, .selected] : [.image, .button]

        symbol.image = switch entry.state {
        case .listed, .tooLarge: UIImage(systemName: "photo")
        case .failed: UIImage(systemName: "exclamationmark.triangle")
        case .loading, .ready: nil
        }
        if case .loading = entry.state { spinner.startAnimating() } else { spinner.stopAnimating() }
        guard entry.file != nil else {
            shown = nil
            drawing?.cancel()
            picture.image = nil
            return
        }
        guard shown != entry.id else { return }
        shown = entry.id
        drawing?.cancel()
        picture.image = previews.cachedThumbnail(entry.id)
        guard picture.image == nil else { return }
        drawing = Task { [weak self] in
            let image = await previews.thumbnail(entry.id)
            guard let self, !Task.isCancelled, self.shown == entry.id else { return }
            self.picture.image = image
            if image == nil { self.symbol.image = UIImage(systemName: "photo.badge.exclamationmark") }
        }
    }
}
