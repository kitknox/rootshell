//
//  PaneImageGallery.swift
//  rootshell
//
//  The images of a pane's agent: a grid of thumbnails, and any of them full
//  size with the others in a strip below. Not Quick Look: that expects its
//  files to be there, and here they load as they are reached.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import UIKit

@MainActor
final class PaneImageGallery: UINavigationController {
    private static let showing = NSHashTable<PaneImageGallery>.weakObjects()

    private let previews: PaneImagePreviews
    private var grid: PaneImageGrid!
    private var pager: PaneImagePager? { topViewController as? PaneImagePager }
    private weak var hostWindow: UIWindow?
    private weak var previousTerminal: Ghostty.TerminalView?

    // MARK: - Opening and closing

    /// Closes the window's gallery, or opens one for `terminal`.
    static func toggle(for terminal: Ghostty.TerminalView) {
        if let open = open(in: terminal.window) {
            open.close()
            return
        }
        guard let previews = terminal.ensureImagePreviews() else {
            terminal.enclosingTerminalScrollView?.showImageNote(
                String(localized: "Image previews are off in Settings", comment: "Note shown over a terminal pane"))
            return
        }
        Task {
            if previews.entries.isEmpty { await previews.update() } else { previews.look() }
            guard !present(previews, at: nil, for: terminal) else { return }
            terminal.enclosingTerminalScrollView?.showImageNote(previews.isUnsupported
                ? String(localized: "Image previews need Perl on this host", comment: "Note shown over a terminal pane")
                : String(localized: "No images in this pane yet", comment: "Note shown over a terminal pane"))
        }
    }

    /// The grid, or the image `id` with the grid behind it. False when there is
    /// nothing to show.
    @discardableResult
    static func present(_ previews: PaneImagePreviews, at id: UUID?, for terminal: Ghostty.TerminalView) -> Bool {
        guard !previews.entries.isEmpty else { return false }
        // A single image needs no grid to find it.
        let start = id.flatMap(previews.entry)?.id ?? (previews.entries.count == 1 ? previews.entries[0].id : nil)
        guard let window = terminal.window, let top = window.rootViewController?.topmostPresented,
              open(in: window) == nil else { return true }
        let gallery = PaneImageGallery(previews: previews, start: start, window: window)
        previews.dismissAnnouncement()
        terminal.enclosingTerminalScrollView?.updateImageStack()
        top.present(gallery, animated: true)
        return true
    }

    /// One UIKit declined to present, or is putting away, doesn't count.
    private static func open(in window: UIWindow?) -> PaneImageGallery? {
        showing.allObjects.first {
            $0.hostWindow === window && $0.presentingViewController != nil && !$0.isBeingDismissed
        }
    }

    private init(previews: PaneImagePreviews, start: UUID?, window: UIWindow) {
        self.previews = previews
        hostWindow = window
        previousTerminal = Ghostty.TerminalView.firstResponder(in: window) as? Ghostty.TerminalView
        super.init(nibName: nil, bundle: nil)
        grid = PaneImageGrid(previews: previews) { [weak self] in self?.show($0) }
        viewControllers = [grid] + (start.map { [PaneImagePager(previews: previews, start: $0, isEntrance: true)] } ?? [])
        overrideUserInterfaceStyle = ThemeManager.shared.currentThemeInfo?.isLight == true ? .light : .dark
        // `.fullScreen` takes MainView out of the window, and on Mac its `onDisappear`
        // closes every tab.
        #if targetEnvironment(macCatalyst)
        let wide = UIModalPresentationStyle.overFullScreen
        #else
        let wide = UIModalPresentationStyle.fullScreen
        #endif
        // A sheet swipes down to close, where the Close button is a reach.
        modalPresentationStyle = window.traitCollection.horizontalSizeClass == .compact ? .pageSheet : wide
        Self.showing.add(self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func show(_ id: UUID) {
        guard topViewController === grid else { return }
        pushViewController(PaneImagePager(previews: previews, start: id, isEntrance: false), animated: true)
    }

    /// Back from an image, the grid is where that one is.
    func reveal(_ id: UUID) { grid.reveal(id) }

    /// The menu item and its shortcut, which opened it. Full screen on iPad,
    /// the pane they would otherwise reach is out of the window.
    @objc func menuToggleImageGallery(_ sender: Any?) { close() }

    /// By way of its presenter, so that a share sheet on top goes too.
    func close() { presentingViewController?.dismiss(animated: true) }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        previews.onChange = { [weak self] in
            guard let self else { return }
            // The pane closed or previews went off, and the files went with them.
            if self.previews.isClosed || self.previews.entries.isEmpty { return self.close() }
            self.grid.historyChanged()
            self.pager?.historyChanged()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard isBeingDismissed else { return }
        previews.onChange = nil
        previews.onScreen = []
        // Let UIKit finish before checking modal and pane focus.
        DispatchQueue.main.async { [weak previousTerminal, weak hostWindow] in
            guard let hostWindow, let previousTerminal, previousTerminal.window === hostWindow else { return }
            previousTerminal.reassertFirstResponderIfFocused()
        }
    }
}

// MARK: - Pages

private final class PaneImagePager: UIPageViewController, UIPageViewControllerDataSource, UIPageViewControllerDelegate,
    UICollectionViewDelegate {
    private let previews: PaneImagePreviews
    /// Oldest first.
    private var entries: [PaneImageEntry]
    private var current: UUID
    /// The gallery opened here rather than at the grid, so Escape closes it.
    private let isEntrance: Bool
    private let titleView = PaneImageTitleView()
    private var strip: UICollectionView!
    private var stripSource: UICollectionViewDiffableDataSource<Int, UUID>!
    private static let stripSide: CGFloat = 48

    init(previews: PaneImagePreviews, start: UUID, isEntrance: Bool) {
        self.previews = previews
        self.isEntrance = isEntrance
        entries = previews.entries
        current = start
        super.init(transitionStyle: .scroll, navigationOrientation: .horizontal, options: [.interPageSpacing: 24])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        dataSource = self
        delegate = self

        navigationItem.titleView = titleView
        navigationItem.rightBarButtonItems = [
            UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.close() }),
            UIBarButtonItem(systemItem: .action, primaryAction: UIAction { [weak self] in self?.share(from: $0.sender) }),
        ]
        addStrip()

        show(current, direction: .forward, animated: false)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        previews.unwant(entries.map(\.id))
        (navigationController as? PaneImageGallery)?.reveal(current)
    }

    private func close() { (navigationController as? PaneImageGallery)?.close() }

    // MARK: Strip

    /// The other images, along the bottom. Not where height is short.
    private func addStrip() {
        let side = Self.stripSide
        let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .absolute(side), heightDimension: .absolute(side)))
        let section = NSCollectionLayoutSection(group: .horizontal(
            layoutSize: .init(widthDimension: .absolute(side), heightDimension: .absolute(side)), subitems: [item]))
        section.interGroupSpacing = 6
        section.contentInsets = .init(top: 0, leading: 12, bottom: 0, trailing: 12)
        let configuration = UICollectionViewCompositionalLayoutConfiguration()
        configuration.scrollDirection = .horizontal
        strip = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewCompositionalLayout(section: section, configuration: configuration))
        strip.backgroundColor = .clear
        strip.showsHorizontalScrollIndicator = false
        strip.allowsFocus = false
        strip.delegate = self
        strip.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(strip)
        NSLayoutConstraint.activate([
            // The safe area ends above it; see `updateStripRoom`.
            strip.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: 6),
            strip.heightAnchor.constraint(equalToConstant: side),
            strip.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        let cells = UICollectionView.CellRegistration<PaneImageCell, UUID> { [weak self] cell, _, id in
            guard let self, let entry = self.previews.entry(id) else { return }
            cell.show(entry, from: self.previews, style: .strip, isCurrent: id == self.current)
        }
        stripSource = .init(collectionView: strip) { view, path, id in view.dequeueConfiguredReusableCell(using: cells, for: path, item: id) }
        updateStrip()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        updateStripRoom()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard strip.bounds.width != stripWidth else { return }
        stripWidth = strip.bounds.width
        centerStrip(animated: false)
    }

    private var stripWidth: CGFloat = 0

    private func updateStripRoom() {
        strip.isHidden = entries.count < 2 || view.bounds.height < 420
        let room = strip.isHidden ? 0 : Self.stripSide + 12
        if additionalSafeAreaInsets.bottom != room { additionalSafeAreaInsets.bottom = room }
    }

    private func updateStrip() {
        let ids = entries.map(\.id)
        if stripSource.snapshot().itemIdentifiers != ids {
            var snapshot = NSDiffableDataSourceSnapshot<Int, UUID>()
            snapshot.appendSections([0])
            snapshot.appendItems(ids)
            stripSource.apply(snapshot, animatingDifferences: false)
            updateStripRoom()
        }
        for path in strip.indexPathsForVisibleItems {
            guard let cell = strip.cellForItem(at: path) as? PaneImageCell, let id = stripSource.itemIdentifier(for: path),
                  let entry = previews.entry(id) else { continue }
            cell.show(entry, from: previews, style: .strip, isCurrent: id == current)
        }
    }

    private func centerStrip(animated: Bool) {
        guard !strip.isHidden, let path = stripSource.indexPath(for: current) else { return }
        strip.scrollToItem(at: path, at: .centeredHorizontally, animated: animated)
    }

    func collectionView(_ view: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt path: IndexPath) {
        if !strip.isHidden, let id = stripSource.itemIdentifier(for: path) { previews.want([id]) }
    }

    func collectionView(_ view: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt path: IndexPath) {
        if let id = stripSource.itemIdentifier(for: path), id != current { previews.unwant([id]) }
    }

    func collectionView(_ view: UICollectionView, didSelectItemAt path: IndexPath) {
        guard let id = stripSource.itemIdentifier(for: path), id != current,
              let from = entries.firstIndex(where: { $0.id == current }), let to = entries.firstIndex(where: { $0.id == id }) else { return }
        show(id, direction: to < from ? .reverse : .forward, animated: false)
    }

    // MARK: Pages

    private func show(_ id: UUID, direction: NavigationDirection, animated: Bool) {
        guard let entry = entries.first(where: { $0.id == id }) else { return }
        setViewControllers([page(for: entry)], direction: direction, animated: animated)
        reached(id)
    }

    private func page(for entry: PaneImageEntry) -> PaneImagePage {
        PaneImagePage(entry: entry) { [weak self] id in self?.previews.load(id) }
    }

    /// Loads the image on screen, trying again if it failed, and its neighbours.
    private func reached(_ id: UUID) {
        current = id
        updateTitle()
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        // By id: loading calls `historyChanged`, which can shorten `entries`.
        let near = [index, index - 1, index + 1].filter(entries.indices.contains).map { entries[$0].id }
        previews.onScreen = Set(near)
        previews.load(id)
        previews.want(Array(near.dropFirst()))
        updateStrip()
        centerStrip(animated: view.window != nil)
    }

    private func updateTitle() {
        guard let index = entries.firstIndex(where: { $0.id == current }) else { return }
        let entry = entries[index]
        titleView.set(entry.name, detail: [
            String(localized: "\(index + 1) of \(entries.count)", comment: "Position in the image gallery"),
            entry.image.date.formatted(date: Calendar.current.isDateInToday(entry.image.date) ? .omitted : .abbreviated, time: .shortened),
        ].joined(separator: " · "))
        navigationItem.rightBarButtonItems?.last?.isEnabled = entry.file != nil
    }

    func historyChanged() {
        guard isViewLoaded else { return }
        // Gone with the machine it was on.
        guard previews.entry(current) != nil else {
            navigationController?.popToRootViewController(animated: true)
            return
        }
        let ids = entries.map(\.id)
        entries = previews.entries
        for case let page as PaneImagePage in children {
            if let entry = previews.entry(page.entry.id) { page.update(entry) }
        }
        // The pager remembers which neighbours it was given, or that there were none.
        let isReordered = entries.map(\.id) != ids
        if isReordered, !isTurning, let shown = viewControllers?.first as? PaneImagePage {
            setViewControllers([shown], direction: .forward, animated: false)
        }
        needsNeighbours = needsNeighbours || (isReordered && isTurning)
        updateStrip()
        updateTitle()
    }

    /// A finger is moving between pages; the pager must not be reset under it.
    private var isTurning = false
    private var needsNeighbours = false

    func pageViewController(_ pager: UIPageViewController, willTransitionTo pending: [UIViewController]) {
        isTurning = true
    }

    func pageViewController(
        _ pager: UIPageViewController, didFinishAnimating finished: Bool, previousViewControllers: [UIViewController],
        transitionCompleted completed: Bool
    ) {
        isTurning = false
        guard let page = viewControllers?.first as? PaneImagePage else { return }
        if needsNeighbours {
            needsNeighbours = false
            setViewControllers([page], direction: .forward, animated: false)
        }
        if completed { reached(page.entry.id) }
    }

    func pageViewController(_ pager: UIPageViewController, viewControllerBefore controller: UIViewController) -> UIViewController? {
        neighbour(of: controller, by: -1)
    }

    func pageViewController(_ pager: UIPageViewController, viewControllerAfter controller: UIViewController) -> UIViewController? {
        neighbour(of: controller, by: 1)
    }

    private func neighbour(of controller: UIViewController, by step: Int) -> PaneImagePage? {
        guard let id = (controller as? PaneImagePage)?.entry.id, let index = entries.firstIndex(where: { $0.id == id }),
              entries.indices.contains(index + step) else { return nil }
        return page(for: entries[index + step])
    }

    // MARK: Keyboard and sharing

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        let commands = [
            UIKeyCommand(input: UIKeyCommand.inputLeftArrow, modifierFlags: [], action: #selector(showPrevious)),
            UIKeyCommand(input: UIKeyCommand.inputRightArrow, modifierFlags: [], action: #selector(showNext)),
            UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(closeFromKeyboard)),
            UIKeyCommand(input: " ", modifierFlags: [], action: #selector(closeFromKeyboard)),
        ]
        commands.forEach { $0.wantsPriorityOverSystemBehavior = true }
        return commands
    }

    @objc private func showPrevious() { step(-1) }
    @objc private func showNext() { step(1) }
    @objc private func closeFromKeyboard() {
        if isEntrance { close() } else { navigationController?.popViewController(animated: true) }
    }

    private func step(_ step: Int) {
        guard let index = entries.firstIndex(where: { $0.id == current }), entries.indices.contains(index + step) else { return }
        // A held arrow key outruns the animation, which would leave the pager confused.
        show(entries[index + step].id, direction: step < 0 ? .reverse : .forward, animated: false)
    }

    private func share(from sender: Any?) {
        guard let file = entries.first(where: { $0.id == current })?.file else { return }
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceItem = sender as? UIBarButtonItem ?? navigationItem.rightBarButtonItems?.last
        present(sheet, animated: true)
    }
}
