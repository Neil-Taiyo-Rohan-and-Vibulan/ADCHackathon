import AVFoundation
import SwiftUI
import Vision

/// Back camera + on-device text recognition, used only to read the start room's door sign.
/// Frames are processed in memory (about 3 per second) and never stored or uploaded.
final class SignScanner: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    /// Called on the main queue with the text lines read from the centre of the frame.
    var onText: (([String]) -> Void)?

    private let queue = DispatchQueue(label: "terpfinder.scanner")
    private var lastRun = Date.distantPast
    private var busy = false
    private var configured = false

    static var isDenied: Bool { AVCaptureDevice.authorizationStatus(for: .video) == .denied }

    func start() {
        queue.async { [self] in
            if !configured { configure() }
            if !session.isRunning { session.startRunning() }
        }
    }

    func stop() {
        queue.async { [self] in if session.isRunning { session.stopRunning() } }
    }

    private func configure() {
        configured = true
        session.beginConfiguration()
        session.sessionPreset = .hd1280x720
        if let cam = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
           let input = try? AVCaptureDeviceInput(device: cam), session.canAddInput(input) {
            session.addInput(input)
        }
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !busy, Date().timeIntervalSince(lastRun) >= 1.0 / 3,
              let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        busy = true; lastRun = Date()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.regionOfInterest = CGRect(x: 0.15, y: 0.25, width: 0.7, height: 0.5)
        try? VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .right).perform([request])
        let strings = (request.results ?? []).compactMap { $0.topCandidates(1).first }
            .filter { $0.confidence >= 0.4 }.map(\.string)
        busy = false
        DispatchQueue.main.async { [weak self] in self?.onText?(strings) }
    }
}

/// Live camera preview.
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.previewLayer.session = session
        v.previewLayer.videoGravity = .resizeAspectFill
        return v
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}
}
