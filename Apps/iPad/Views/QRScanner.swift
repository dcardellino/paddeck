import AVFoundation
import SwiftUI
import UIKit

/// A camera preview that reports the first QR code it sees.
struct QRScanner: UIViewRepresentable {
    enum Problem: Equatable {
        case noCamera
        case denied
    }

    var onCode: (String) -> Void
    var onProblem: (Problem) -> Void

    func makeUIView(context: Context) -> ScannerView {
        let view = ScannerView()
        view.onCode = onCode
        view.onProblem = onProblem
        view.start()
        return view
    }

    func updateUIView(_ view: ScannerView, context: Context) {
        view.onCode = onCode
        view.onProblem = onProblem
    }

    static func dismantleUIView(_ view: ScannerView, coordinator: ()) {
        view.stop()
    }
}

final class ScannerView: UIView, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?
    var onProblem: ((QRScanner.Problem) -> Void)?
    private let capture = CaptureSession()
    private var lastCode: String?

    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    private var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

    func start() {
        backgroundColor = .black
        previewLayer.videoGravity = .resizeAspectFill
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configure()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                Task { @MainActor in
                    if granted { self?.configure() } else { self?.onProblem?(.denied) }
                }
            }
        default:
            onProblem?(.denied)
        }
    }

    func stop() {
        capture.stop()
    }

    private func configure() {
        let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
            ?? AVCaptureDevice.default(for: .video)
        guard let device, let input = try? AVCaptureDeviceInput(device: device) else {
            onProblem?(.noCamera)
            return
        }
        let session = capture.session
        let output = AVCaptureMetadataOutput()
        session.beginConfiguration()
        guard session.canAddInput(input), session.canAddOutput(output) else {
            session.commitConfiguration()
            onProblem?(.noCamera)
            return
        }
        session.addInput(input)
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        if output.availableMetadataObjectTypes.contains(.qr) { output.metadataObjectTypes = [.qr] }
        session.commitConfiguration()
        previewLayer.session = session
        updateOrientation()
        capture.start()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateOrientation()
    }

    private func updateOrientation() {
        guard let connection = previewLayer.connection, connection.isVideoOrientationSupported,
              let orientation = window?.windowScene?.interfaceOrientation else { return }
        connection.videoOrientation = switch orientation {
        case .landscapeLeft: .landscapeLeft
        case .landscapeRight: .landscapeRight
        case .portraitUpsideDown: .portraitUpsideDown
        default: .portrait
        }
    }

    nonisolated func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject],
                                    from connection: AVCaptureConnection) {
        let codes = metadataObjects.compactMap { ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }
        MainActor.assumeIsolated {
            guard let code = codes.first, code != lastCode else { return }
            lastCode = code
            onCode?(code)
        }
    }
}

/// Owns the capture session, which must be started and stopped off the main thread.
private final class CaptureSession: @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "PadDeck camera")

    func start() {
        queue.async { [self] in if !session.isRunning { session.startRunning() } }
    }

    func stop() {
        queue.async { [self] in if session.isRunning { session.stopRunning() } }
    }
}
