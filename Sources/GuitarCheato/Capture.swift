import AVFoundation
import SoloCore
import SwiftUI

/// Common device handling for the microphone and the webcam. Nothing captured is stored or sent anywhere.
class CaptureSource: NSObject, ObservableObject {
    enum Status: Equatable { case off, denied, noDevice, failed(String), running }
    @Published var status = Status.off
    @Published var devices: [AVCaptureDevice] = []
    @Published var deviceID: String { didSet { if deviceID != oldValue { if !choosing { prefs.set(deviceID, forKey: key) }; if status != .off { start() } } } }
    let session = AVCaptureSession()
    let queue: DispatchQueue
    private let media: AVMediaType, key: String
    /// True while the app, not the user, is picking a device; such picks are not remembered.
    private var choosing = false

    init(_ media: AVMediaType, key: String) {
        self.media = media; self.key = key
        queue = DispatchQueue(label: key, qos: .userInitiated)
        deviceID = prefs.string(forKey: key) ?? ""
        super.init()
        refresh()
        for n in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        }
    }

    func refresh() {
        let types: [AVCaptureDevice.DeviceType] = media == .audio ? [.microphone, .external] : [.builtInWideAngleCamera, .external, .continuityCamera]
        devices = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: media, position: .unspecified).devices
        if !devices.contains(where: { $0.uniqueID == deviceID }) {
            choosing = true; deviceID = preferred?.uniqueID ?? ""; choosing = false
        }
    }

    /// HDMI capture cards also present themselves as cameras, so look for an actual one first.
    private var preferred: AVCaptureDevice? {
        let usual = AVCaptureDevice.default(for: media) ?? devices.first
        guard media == .video else { return usual }
        let isCam = { (d: AVCaptureDevice) in d.deviceType == .builtInWideAngleCamera || d.localizedName.localizedCaseInsensitiveContains("cam") }
        return usual.flatMap { isCam($0) ? $0 : nil } ?? devices.first(where: isCam) ?? usual
    }

    func start() {
        AVCaptureDevice.requestAccess(for: media) { ok in
            DispatchQueue.main.async {
                guard ok else { self.status = .denied; return }
                guard let d = self.devices.first(where: { $0.uniqueID == self.deviceID }) else { self.status = .noDevice; return }
                self.status = .running
                self.queue.async {
                    do {
                        self.session.beginConfiguration()
                        self.session.inputs.forEach(self.session.removeInput)
                        let input = try AVCaptureDeviceInput(device: d)
                        if self.session.canAddInput(input) { self.session.addInput(input) }
                        self.configure(d)
                        self.session.commitConfiguration()
                        if !self.session.isRunning { self.session.startRunning() }
                    } catch {
                        self.session.commitConfiguration()
                        DispatchQueue.main.async { self.status = .failed(error.localizedDescription) }
                    }
                }
            }
        }
    }

    func stop() { status = .off; queue.async { self.session.stopRunning() } }
    func configure(_ device: AVCaptureDevice) {}

    func hostSeconds(_ b: CMSampleBuffer) -> Double {
        let t = CMSampleBufferGetPresentationTimeStamp(b)
        guard let c = session.synchronizationClock else { return t.seconds }
        return CMSyncConvertTime(t, from: c, to: CMClockGetHostTimeClock()).seconds
    }
}

final class Mic: CaptureSource, AVCaptureAudioDataOutputSampleBufferDelegate {
    @Published var heard: Double?
    @Published var level: Float = 0
    /// Called on the main thread with frames stamped in host seconds.
    var onFrames: (([PitchFrame]) -> Void)?
    private let detector = PitchDetector(sampleRate: 44_100)
    private let output = AVCaptureAudioDataOutput()
    private var loudness: [Float] = []

    init() { super.init(.audio, key: "micDevice") }

    override func configure(_ device: AVCaptureDevice) {
        guard session.outputs.isEmpty else { return }
        output.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100,
                                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
                                AVLinearPCMIsBigEndianKey: false]
        output.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(output) { session.addOutput(output) }
    }

    func captureOutput(_ o: AVCaptureOutput, didOutput b: CMSampleBuffer, from c: AVCaptureConnection) {
        guard let block = CMSampleBufferGetDataBuffer(b), let format = CMSampleBufferGetFormatDescription(b),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format) else { return }
        var raw = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / 4)
        guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: raw.count * 4, destination: &raw) == noErr else { return }
        let frames = detector.process(ChannelPicker.pick(raw, channels: Int(asbd.pointee.mChannelsPerFrame), loudness: &loudness), at: hostSeconds(b))
        guard let last = frames.last else { return }
        DispatchQueue.main.async { self.heard = last.midi; self.level = last.rms; self.onFrames?(frames) }
    }
}

final class Camera: CaptureSource, AVCaptureVideoDataOutputSampleBufferDelegate {
    @Published var reading: HandTracker.Reading?
    @Published var aspect: CGFloat = 9.0 / 16
    @Published var mirrored = prefs.object(forKey: "mirror") as? Bool ?? true { didSet { prefs.set(mirrored, forKey: "mirror") } }
    @Published private(set) var neck: Neck?
    var onHand: ((HandFrame) -> Void)?
    private let tracker = HandTracker()
    private let output = AVCaptureVideoDataOutput()
    private var lastRun = 0.0

    init() { super.init(.video, key: "cameraDevice") }

    func setNeck(_ n: Neck?) { neck = n; queue.async { self.tracker.setNeck(n) } }

    override func configure(_ device: AVCaptureDevice) {
        for p in [AVCaptureSession.Preset.hd1920x1080, .hd1280x720, .high] where session.canSetSessionPreset(p) { session.sessionPreset = p; break }
        guard session.outputs.isEmpty else { return }
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(output) { session.addOutput(output) }
    }

    func captureOutput(_ o: AVCaptureOutput, didOutput b: CMSampleBuffer, from c: AVCaptureConnection) {
        let t = hostSeconds(b)
        guard t - lastRun > 0.06, let p = CMSampleBufferGetImageBuffer(b) else { return }
        lastRun = t
        let r = tracker.process(p)
        let a = CGFloat(CVPixelBufferGetHeight(p)) / CGFloat(CVPixelBufferGetWidth(p))
        DispatchQueue.main.async {
            guard self.status == .running else { return }
            self.reading = r
            if self.aspect != a { self.aspect = a }
            if !r.frets.isEmpty { self.onHand?(HandFrame(time: t, frets: r.frets)) }
        }
    }
}

struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession
    let mirrored: Bool
    final class Host: NSView {
        let preview: AVCaptureVideoPreviewLayer
        init(_ s: AVCaptureSession) { preview = AVCaptureVideoPreviewLayer(session: s); super.init(frame: .zero); wantsLayer = true; preview.videoGravity = .resize; layer = preview }
        required init?(coder: NSCoder) { fatalError() }
    }
    func makeNSView(context: Context) -> Host { Host(session) }
    func updateNSView(_ v: Host, context: Context) {
        guard let c = v.preview.connection, c.isVideoMirroringSupported else { return }
        c.automaticallyAdjustsVideoMirroring = false; c.isVideoMirrored = mirrored
    }
}
