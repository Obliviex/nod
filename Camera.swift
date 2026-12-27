import AVFoundation
import CoreImage
import SwiftUI

/// Hands over pictures from the camera, one at a time. Nothing is ever written to disk.
final class Camera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "nod.camera")
    private let context = CIContext()
    private var onPicture: ((CGImage) -> Void)?
    private var ready: String?

    static var all: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera], mediaType: .video, position: .unspecified).devices
    }
    static var status: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .video) }
    static var allowed: Bool { status == .authorized }
    /// Whether the camera may be used, asking first if macOS hasn't asked yet. It forgets the answer after an update.
    static func ask() async -> Bool { status == .notDetermined ? await AVCaptureDevice.requestAccess(for: .video) : allowed }

    /// Gets the camera set up without turning it on, so starting it later is quick.
    func prepare(_ id: String) { queue.async { [self] in _ = setUp(id) } }

    private func setUp(_ id: String) -> Bool {
        guard Camera.allowed, let device = Camera.all.first(where: { $0.uniqueID == id }) ?? .default(for: .video) ?? Camera.all.first else { return false }
        if ready == device.uniqueID, !session.inputs.isEmpty, !session.outputs.isEmpty { return true }
        guard let input = try? AVCaptureDeviceInput(device: device) else { return false }
        session.beginConfiguration()
        session.inputs.forEach(session.removeInput)
        session.outputs.forEach(session.removeOutput)
        session.sessionPreset = session.canSetSessionPreset(.hd1280x720) ? .hd1280x720 : .high
        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        if session.canAddInput(input) { session.addInput(input) }
        if session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()
        ready = device.uniqueID
        return true
    }

    /// Pictures arrive on a background queue; any that come in while one is still being looked at are skipped.
    func start(_ id: String, _ onPicture: @escaping (CGImage) -> Void) {
        queue.async { [self] in
            guard setUp(id) else { return }
            self.onPicture = onPicture
            session.startRunning()
        }
    }
    func stop() {
        queue.async { [self] in
            onPicture = nil
            if session.isRunning { session.stopRunning() }
        }
    }
    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let onPicture, let pixels = CMSampleBufferGetImageBuffer(sample) else { return }
        autoreleasepool {
            let image = CIImage(cvPixelBuffer: pixels)
            if let picture = context.createCGImage(image, from: image.extent) { onPicture(picture) }
        }
    }
}

struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        view.layer = layer
        view.wantsLayer = true
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {
        // like a mirror
        if let c = (view.layer as? AVCaptureVideoPreviewLayer)?.connection, c.isVideoMirroringSupported { c.automaticallyAdjustsVideoMirroring = false; c.isVideoMirrored = true }
    }
}
