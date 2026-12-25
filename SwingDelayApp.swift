import SwiftUI
import AVFoundation
import CoreImage
import ImageIO

@main
struct SwingDelayApp: App {
    var body: some Scene { WindowGroup { ContentView() } }
}

final class Camera: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    // 画面用(メインスレッドで更新)
    @Published var image: UIImage?
    @Published var message = "準備中…"
    @Published var paused = false
    @Published var count = 0
    @Published var index = 0

    // 以下は queue の中だけで触る
    private let queue = DispatchQueue(label: "camera")
    private let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let context = CIContext()
    private var frames: [(time: Double, data: Data)] = []
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var position = AVCaptureDevice.Position.back
    private var delay = 8.0
    private var frozen = false

    func start() {
        AVCaptureDevice.requestAccess(for: .video) { ok in
            guard ok else {
                DispatchQueue.main.async { self.message = "設定アプリでカメラを許可してください" }
                return
            }
            self.queue.async {
                self.configure()
                self.session.startRunning()
            }
        }
    }

    private func configure() {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .hd1280x720
        session.inputs.forEach { session.removeInput($0) }
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else { return }
        session.addInput(input)
        if !session.outputs.contains(output) && session.canAddOutput(output) {
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: queue)
            session.addOutput(output)
        }
        rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        if let c = output.connection(with: .video), c.isVideoMirroringSupported {
            c.automaticallyAdjustsVideoMirroring = false
            c.isVideoMirrored = position == .front
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if let angle = rotation?.videoRotationAngleForHorizonLevelCapture,
           connection.isVideoRotationAngleSupported(angle), connection.videoRotationAngle != angle {
            connection.videoRotationAngle = angle
        }
        guard !frozen, let pixels = CMSampleBufferGetImageBuffer(buffer) else { return }
        let small = CIImage(cvPixelBuffer: pixels).transformed(by: CGAffineTransform(scaleX: 0.75, y: 0.75))
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        guard let data = context.jpegRepresentation(of: small, colorSpace: CGColorSpaceCreateDeviceRGB(), options: [quality: 0.7]) else { return }

        let now = CACurrentMediaTime()
        frames.append((now, data))
        while let first = frames.first, now - first.time > 31 { frames.removeFirst() }

        let waiting = delay - (now - frames[0].time)
        let frame = frames.last { $0.time <= now - delay }
        let picture = frame.flatMap { UIImage(data: $0.data) }
        DispatchQueue.main.async {
            if self.paused { return }
            self.image = picture
            self.message = picture == nil ? "あと \(Int(max(waiting, 0).rounded(.up))) 秒で映ります" : ""
        }
    }

    func setDelay(_ value: Double) { queue.async { self.delay = value } }

    func clear() {
        paused = false
        image = nil
        queue.async {
            self.frames = []
            self.frozen = false
        }
    }

    func flip() {
        clear()
        queue.async {
            self.position = self.position == .back ? .front : .back
            self.configure()
        }
    }

    func togglePause() {
        if paused { clear(); return }
        queue.async {
            guard !self.frames.isEmpty else { return }
            self.frozen = true
            let total = self.frames.count
            let current = self.frames.lastIndex { $0.time <= CACurrentMediaTime() - self.delay } ?? total - 1
            DispatchQueue.main.async {
                self.paused = true
                self.message = ""
                self.count = total
                self.seek(current)
            }
        }
    }

    func seek(_ i: Int) {
        index = min(max(i, 0), count - 1)
        let target = index
        queue.async {
            guard self.frozen, self.frames.indices.contains(target) else { return }
            let picture = UIImage(data: self.frames[target].data)
            DispatchQueue.main.async { self.image = picture }
        }
    }
}

struct ContentView: View {
    @StateObject private var camera = Camera()
    @State private var delay = 8.0
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                Color.black
                if let image = camera.image {
                    Image(uiImage: image).resizable().scaledToFit()
                }
                Text(camera.message).font(.title2).foregroundColor(.white)
            }
            HStack {
                Text("遅れ \(Int(delay))秒").monospacedDigit()
                Slider(value: $delay, in: 1...30, step: 1)
            }
            if camera.paused && camera.count > 1 {
                HStack {
                    Button("◀︎") { camera.seek(camera.index - 1) }
                    Slider(value: Binding(get: { Double(camera.index) },
                                          set: { camera.seek(Int($0)) }),
                           in: 0...Double(camera.count - 1))
                    Button("▶︎") { camera.seek(camera.index + 1) }
                }
            }
            HStack(spacing: 24) {
                Button(camera.paused ? "再開" : "一時停止") { camera.togglePause() }
                Button("前後カメラ切替") { camera.flip() }
            }
            .buttonStyle(.borderedProminent)
        }
        .padding()
        .preferredColorScheme(.dark)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            camera.start()
        }
        .onChange(of: delay) { value in camera.setDelay(value) }
        .onChange(of: phase) { value in
            if value == .active { camera.clear() }
        }
    }
}
