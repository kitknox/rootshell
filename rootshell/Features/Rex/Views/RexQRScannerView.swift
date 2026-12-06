//
//  RexQRScannerView.swift
//  rootshell
//
//  A camera view that reports the text of the QR codes it sees. iPhone and
//  iPad only: a Mac or a headset takes a pasted link instead.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

#if !targetEnvironment(macCatalyst) && !os(visionOS)

import AVFoundation
import SwiftUI
import UIKit

struct RexQRScannerView: UIViewControllerRepresentable {
    /// Called on the main actor, once for each new code text.
    let onCode: (String) -> Void

    func makeUIViewController(context: Context) -> RexQRScannerController {
        let controller = RexQRScannerController()
        controller.onCode = onCode
        return controller
    }

    func updateUIViewController(_ controller: RexQRScannerController, context: Context) {
        controller.onCode = onCode
    }
}

final class RexQRScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?

    // Started and stopped off the main thread, as the session requires.
    private nonisolated(unsafe) let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.rootshell.rex.scanner")
    private var preview: AVCaptureVideoPreviewLayer?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var isConfigured = false
    private var lastCode: String?
    private let messageLabel = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        messageLabel.textColor = .white
        messageLabel.font = .preferredFont(forTextStyle: .footnote)
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 0
        messageLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(messageLabel)
        NSLayoutConstraint.activate([
            messageLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            messageLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            messageLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16)
        ])

        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configure()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                Task { @MainActor [weak self] in
                    if granted { self?.configure() } else { self?.showDenied() }
                }
            }
        default:
            showDenied()
        }
    }

    private func showDenied() {
        messageLabel.text = String(
            localized: "Allow camera access in Settings to scan a code, or paste the pairing link instead.",
            comment: "Rex QR scanner: camera access was denied")
    }

    private func configure() {
        guard !isConfigured else { return }
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
            messageLabel.text = String(
                localized: "No camera is available. Paste the pairing link instead.",
                comment: "Rex QR scanner: the device has no usable camera")
            return
        }
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return }
        session.addInput(input)
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]

        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = view.bounds
        view.layer.insertSublayer(preview, at: 0)
        self.preview = preview
        rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: preview)
        isConfigured = true
        applyRotation()
        setRunning(true)
    }

    private func setRunning(_ running: Bool) {
        guard isConfigured else { return }
        let session = self.session
        sessionQueue.async {
            if running, !session.isRunning {
                session.startRunning()
            } else if !running, session.isRunning {
                session.stopRunning()
            }
        }
    }

    private func applyRotation() {
        guard let rotation, let connection = preview?.connection else { return }
        let angle = rotation.videoRotationAngleForHorizonLevelPreview
        if connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
        applyRotation()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        setRunning(true)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        setRunning(false)
    }

    nonisolated func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard let text = (metadataObjects.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }
        // Delivered on the main queue, as asked for above.
        MainActor.assumeIsolated {
            guard text != lastCode else { return }
            lastCode = text
            onCode?(text)
        }
    }
}

#endif
