import AVFoundation
import UIKit

final class CameraManager: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private(set) var profile = Profile.hi
    var onFrame: ((CMSampleBuffer) -> Void)?
    var onSession: ((AVCaptureSession) -> Void)?
    private var dropCount = 0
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
    // /var/jb/var/camapp.opts içine boşlukla ayrılmış anahtarlar: orient framedur mainq bgra
    private let opts: String = (try? String(contentsOfFile: "/var/jb/var/camapp.opts")) ?? ""
    private var totalFrames = 0

    func start() {
        Log.w("authStatus=\(AVCaptureDevice.authorizationStatus(for: .video).rawValue) (3=authorized) ios=\(UIDevice.current.systemVersion)")
        for d in AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera],
                                                   mediaType: .video, position: .unspecified).devices {
            Log.w("device: \(d.localizedName) pos=\(d.position.rawValue) suspended=\(d.isSuspended)")
        }
        AVCaptureDevice.requestAccess(for: .video) { ok in
            guard ok else { Status.lastError = "camera permission denied"; Log.w("camera permission denied"); return }
            self.ctrlQ.async { self.build() }
        }
        let nc = NotificationCenter.default
        nc.addObserver(forName: .AVCaptureSessionRuntimeError, object: nil, queue: nil) { [weak self] n in
            self?.scheduleRestart("runtime error: \(n.userInfo ?? [:])")
        }
        nc.addObserver(forName: .AVCaptureSessionWasInterrupted, object: nil, queue: nil) { n in
            Log.w("interrupted: \(n.userInfo ?? [:])")
        }
        nc.addObserver(forName: .AVCaptureSessionInterruptionEnded, object: nil, queue: nil) { [weak self] _ in
            Log.w("interruption ended")
            self?.scheduleRestart("interruption ended")
        }
        let t = DispatchSource.makeTimerSource(queue: ctrlQ)
        t.schedule(deadline: .now() + 5, repeating: 5)
        t.setEventHandler { [weak self] in
            guard let s = self else { return }
            if let ss = s.session {
                s.tickN += 1
                if s.tickN % 2 == 0 { Log.w("diag: running=\(ss.isRunning) interrupted=\(ss.isInterrupted) frames=\(s.totalFrames) drops=\(s.dropCount)") }
            }
            if Date().timeIntervalSince(s.lastFrame) > 30 { s.scheduleRestart("watchdog: 30s no frames") }
        }
        t.resume(); watchdog = t
    }

    func apply(_ p: Profile) {
        ctrlQ.async { self.profile = p; Log.w("profile -> \(p.w)x\(p.h)@\(p.fps)"); self.build() }
    }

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
        let s = AVCaptureSession()
        s.automaticallyConfiguresApplicationAudioSession = false  // ses yok
        s.beginConfiguration()
        s.sessionPreset = profile.preset
        guard let dev = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
              let inp = try? AVCaptureDeviceInput(device: dev), s.canAddInput(inp) else {
            s.commitConfiguration(); scheduleRestart("front camera/input unavailable"); return
        }
        s.addInput(inp)
        let out = AVCaptureVideoDataOutput()
        let fmt = opts.contains("bgra") ? kCVPixelFormatType_32BGRA : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: fmt]
        out.alwaysDiscardsLateVideoFrames = true
        out.setSampleBufferDelegate(self, queue: opts.contains("mainq") ? DispatchQueue.main : frameQ)
        guard s.canAddOutput(out) else { s.commitConfiguration(); scheduleRestart("cannot add output"); return }
        s.addOutput(out)
        // DOĞRULA: ön kamera sensörü yatay gelir; yönü cihazda test et.
        if opts.contains("orient"), let c = out.connection(with: .video), c.isVideoOrientationSupported { c.videoOrientation = .landscapeRight }
        s.commitConfiguration()
        if opts.contains("framedur") || profile.fps < 30 { do {
            try dev.lockForConfiguration()
            let d = CMTime(value: 1, timescale: CMTimeScale(profile.fps))
            dev.activeVideoMinFrameDuration = d
            dev.activeVideoMaxFrameDuration = d
            dev.unlockForConfiguration()
        } catch { Log.w("lockForConfiguration failed: \(error)") } }
        s.startRunning()
        session = s
        lastFrame = Date()
        Log.w("input format: \(dev.activeFormat)")
        DispatchQueue.main.async { self.onSession?(s) }
        Log.w("opts=[\(opts)]")
        ctrlQ.asyncAfter(deadline: .now() + 3) {
            for o in s.outputs { for c in o.connections { Log.w("conn enabled=\(c.isEnabled) active=\(c.isActive) out=\(type(of: o))") } }
        }
        Log.w("session started preset=\(profile.preset.rawValue) fps=\(profile.fps) running=\(s.isRunning)")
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
        if dropCount <= 3 { Log.w("frame dropped (reason attachment: \(CMGetAttachment(sampleBuffer, key: kCMSampleBufferAttachmentKey_DroppedFrameReason, attachmentModeOut: nil) as Any))") }
    }
}
