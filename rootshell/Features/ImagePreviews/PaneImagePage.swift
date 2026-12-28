//
//  PaneImagePage.swift
//  rootshell
//
//  One image of the gallery: the picture with zooming, or what stands in its
//  way.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import UIKit

final class PaneImagePage: UIViewController, UIScrollViewDelegate {
    private(set) var entry: PaneImageEntry
    private let onLoad: (UUID) -> Void
    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private var decoding: Task<Void, Never>?
    private var decodedFile: URL?
    private var fittedSize: CGSize = .zero

    init(entry: PaneImageEntry, onLoad: @escaping (UUID) -> Void) {
        self.entry = entry
        self.onLoad = onLoad
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { decoding?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        scrollView.delegate = self
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.frame = view.bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        imageView.isAccessibilityElement = true
        imageView.accessibilityTraits = .image
        imageView.accessibilityLabel = entry.name
        scrollView.addSubview(imageView)
        view.addSubview(scrollView)

        spinner.hidesWhenStopped = true
        spinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
        ])

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)
        refresh()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if view.bounds.size != fittedSize { fit() }
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        fit()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        scrollView.zoomScale = scrollView.minimumZoomScale
    }

    func update(_ entry: PaneImageEntry) {
        guard entry != self.entry else { return }
        self.entry = entry
        if isViewLoaded { refresh() }
    }

    // MARK: - States

    private func refresh() {
        switch entry.state {
        case .ready(let file):
            guard file != decodedFile else { return }
            decode(file)
        case .listed, .loading:
            showMessage(nil)
            if imageView.image == nil { spinner.startAnimating() }
        case .failed:
            showMessage(String(localized: "Couldn’t Load Image", comment: "Image gallery"), symbol: "exclamationmark.triangle",
                        retry: true)
        case .tooLarge:
            showMessage(
                String(localized: "Too Large to Preview", comment: "Image gallery"), symbol: "photo.badge.exclamationmark",
                detail: ByteCountFormatter.string(fromByteCount: entry.image.size, countStyle: .file))
        }
    }

    private func showMessage(_ text: String?, symbol: String = "", detail: String? = nil, retry: Bool = false) {
        guard let text else {
            contentUnavailableConfiguration = nil
            return
        }
        spinner.stopAnimating()
        var configuration = UIContentUnavailableConfiguration.empty()
        configuration.image = UIImage(systemName: symbol)
        configuration.text = text
        configuration.secondaryText = detail
        if retry {
            configuration.button = .borderless()
            configuration.button.title = String(localized: "Try Again", comment: "Image gallery")
            configuration.buttonProperties.primaryAction = UIAction { [weak self] _ in
                guard let self else { return }
                self.onLoad(self.entry.id)
            }
        }
        contentUnavailableConfiguration = configuration
    }

    private func decode(_ file: URL) {
        decodedFile = file
        decoding?.cancel()
        showMessage(nil)
        if imageView.image == nil { spinner.startAnimating() }
        decoding = Task { [weak self] in
            let image = await PaneImageThumbnail.full(of: file)
            guard let self, !Task.isCancelled else { return }
            self.spinner.stopAnimating()
            self.imageView.image = image
            if image == nil {
                self.showMessage(
                    String(localized: "Can’t Show This Image", comment: "Image gallery"), symbol: "photo.badge.exclamationmark")
            } else {
                self.fit()
            }
        }
    }

    // MARK: - Zooming

    /// Fits the image in the page, up to a point for each of its pixels: icons
    /// stay small, but can be zoomed.
    private func fit() {
        fittedSize = view.bounds.size
        guard let image = imageView.image, case let size = image.size, size.width > 0, size.height > 0, fittedSize.width > 0 else { return }
        scrollView.zoomScale = 1
        let safe = view.bounds.inset(by: view.safeAreaInsets)
        let scale = min(safe.width / size.width, safe.height / size.height, image.scale)
        imageView.frame = CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale)
        scrollView.contentSize = imageView.bounds.size
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = max(4, 2 / scale)
        center()
    }

    private func center() {
        let content = imageView.frame.size, insets = view.safeAreaInsets
        let vertical = max(0, (scrollView.bounds.height - insets.top - insets.bottom - content.height) / 2)
        let horizontal = max(0, (scrollView.bounds.width - insets.left - insets.right - content.width) / 2)
        scrollView.contentInset = UIEdgeInsets(
            top: insets.top + vertical, left: insets.left + horizontal,
            bottom: insets.bottom + vertical, right: insets.right + horizontal)
        if scrollView.zoomScale == scrollView.minimumZoomScale {
            scrollView.contentOffset = CGPoint(x: -scrollView.contentInset.left, y: -scrollView.contentInset.top)
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView.image == nil ? nil : imageView }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { center() }

    @objc private func toggleZoom(_ tap: UITapGestureRecognizer) {
        guard scrollView.zoomScale <= scrollView.minimumZoomScale else {
            scrollView.setZoomScale(scrollView.minimumZoomScale, animated: true)
            return
        }
        let point = tap.location(in: imageView)
        let scale = min(3, scrollView.maximumZoomScale)
        let size = CGSize(width: scrollView.bounds.width / scale, height: scrollView.bounds.height / scale)
        scrollView.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height),
                        animated: true)
    }
}
