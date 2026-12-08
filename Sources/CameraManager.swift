import AVFoundation
import UIKit

final class CameraManager: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    var overrideProfile: Profile?
    var profile: Profile { overrideProfile ?? Profile.fromSettings() }
    var onFrame: ((CMSampleBuffer) -> Void)?
    var onSession: ((AVCaptureSession) -> Void)?
    private(set) var dropCount = 0
    private(set) var totalFrames = 0
    private let ctrlQ = DispatchQueue(label: "cam.ctrl")
    private let frameQ = DispatchQueue(label: "cam.frames")
    private var session: AVCaptureSession?
    private var lastFrame = Date()
    private var backoff = 1.0
    private var restartPending = false
    private let lock = NSLock()
    private var frameCount = 0
    private var lastFPSRead = Date()
    private var watchdog: DispatchSourceTimer?
    private var tickN = 0
    private var firstFrameLogged = false

    func start() {
        Log.w("authStatus=\(AVCaptureDevice.authorizationStatus(for: .video).rawValue) (3=authorized) ios=\(UIDevice.current.systemVersion)")
        AVCaptureDevice.requestAccess(for: .video) { ok in
            guard ok else { Status.lastError = "camera permission denied"; Log.w("camera permission denied"); return }
            self.ctrlQ.async { self.build() }
        }
        let nc = NotificationCenter.default
        nc.addObserver(forName: .AVCaptureSessionRuntimeError, object: nil, queue: nil) { [weak self] n in
            self?.scheduleRestart("runtime error: \(n.userInfo ?? [:])")
        }
        nc.addObserver(forName: .AVCaptureSessionWasInterrupted, object: nil, queue: nil) { n in Log.w("interrupted: \(n.userInfo ?? [:])") }
        nc.addObserver(forName: .AVCaptureSessionInterruptionEnded, object: nil, queue: nil) { [weak self] _ in
            Log.w("interruption ended"); self?.scheduleRestart("interruption ended")
        }
        let t = DispatchSource.makeTimerSource(queue: ctrlQ)
        t.schedule(deadline: .now() + 5, repeating: 5)
        t.setEventHandler { [weak self] in
            guard let s = self else { return }
            if let ss = s.session {
                s.tickN += 1
                if s.tickN % 2 == 0 { Log.w("diag: running=\(ss.isRunning) interrupted=\(ss.isInterrupted) frames=\(s.totalFrames) drops=\(s.dropCount)") }
            }
            if Date().timeIntervalSince(s.lastFrame) > Double(max(5, Settings.int("cam.watchdog"))) { s.scheduleRestart("watchdog: no frames") }
        }
        t.resume(); watchdog = t
    }

    func apply(_ p: Profile?) { ctrlQ.async { self.overrideProfile = p; Log.w("profile override=\(p != nil)"); self.build() } }
    func reload() { ctrlQ.async { Log.w("reload"); self.backoff = 1; self.build() } }

    func takeFPS() -> Double {
        lock.lock(); defer { lock.unlock() }
        let dt = Date().timeIntervalSince(lastFPSRead)
        let f = dt > 0 ? Double(frameCount) / dt : 0
        frameCount = 0; lastFPSRead = Date()
        return f
    }

    private func scheduleRestart(_ reason: String) {
        ctrlQ.async {
            guard !self.restartPending else { return }
            self.restartPending = true
            Status.lastError = reason
            Log.w("restart in \(self.backoff)s: \(reason)")
            let d = self.backoff
            self.backoff = min(self.backoff * 2, 60)
            self.ctrlQ.asyncAfter(deadline: .now() + d) { self.restartPending = false; self.build() }
        }
    }

    private func build() {
        session?.stopRunning(); session = nil
        let prof = profile
        let s = AVCaptureSession()
        s.automaticallyConfiguresApplicationAudioSession = false  // ses yok
        s.beginConfiguration()
        s.sessionPreset = prof.preset
        guard let dev = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
              let inp = try? AVCaptureDeviceInput(device: dev), s.canAddInput(inp) else {
            s.commitConfiguration(); scheduleRestart("front camera/input unavailable"); return
        }
        s.addInput(inp)
        let out = AVCaptureVideoDataOutput()
        let fmt = Settings.str("cam.pixfmt") == "bgra" ? kCVPixelFormatType_32BGRA : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: fmt]
        out.alwaysDiscardsLateVideoFrames = true
        out.setSampleBufferDelegate(self, queue: Settings.bool("cam.mainq") ? DispatchQueue.main : frameQ)
        guard s.canAddOutput(out) else { s.commitConfiguration(); scheduleRestart("cannot add output"); return }
        s.addOutput(out)
        if Settings.bool("cam.orient"), let c = out.connection(with: .video), c.isVideoOrientationSupported { c.videoOrientation = .landscapeRight }
        s.commitConfiguration()
        if Settings.bool("cam.framedur") || prof.fps < 30 {
            do {
                try dev.lockForConfiguration()
                let d = CMTime(value: 1, timescale: CMTimeScale(prof.fps))
                dev.activeVideoMinFrameDuration = d
                dev.activeVideoMaxFrameDuration = d
                dev.unlockForConfiguration()
            } catch { Log.w("lockForConfiguration failed: \(error)") }
        }
        s.startRunning()
        session = s
        lastFrame = Date()
        firstFrameLogged = false
        Log.w("session started preset=\(prof.preset.rawValue) fps=\(prof.fps) pix=\(Settings.str("cam.pixfmt")) mainq=\(Settings.bool("cam.mainq")) running=\(s.isRunning)")
        DispatchQueue.main.async { self.onSession?(s) }
        ctrlQ.asyncAfter(deadline: .now() + 3) {
            for o in s.outputs { for c in o.connections { Log.w("conn enabled=\(c.isEnabled) active=\(c.isActive)") } }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if !firstFrameLogged { firstFrameLogged = true; Log.w("didOutput: FIRST FRAME") }
        lastFrame = Date()
        lock.lock(); frameCount += 1; totalFrames += 1; lock.unlock()
        if backoff > 1 { ctrlQ.async { self.backoff = 1 } }
        onFrame?(sampleBuffer)
    }

    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        dropCount += 1
        if dropCount <= 3 { Log.w("frame dropped") }
    }
}
