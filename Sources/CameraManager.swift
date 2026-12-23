import AVFoundation
import UIKit

final class CameraManager: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    var onFrame: ((CMSampleBuffer) -> Void)?
    var onSession: ((AVCaptureSession) -> Void)?

    private let ctrlQ = DispatchQueue(label: "cam.ctrl")
    private let frameQ = DispatchQueue(label: "cam.frames", qos: .userInitiated)
    private let lock = NSLock()

    private var _overrideProfile: Profile?
    private var _dropCount = 0
    private var _totalFrames = 0
    private var _frameCount = 0
    private var _lastFPSRead = ProcessInfo.processInfo.systemUptime
    private var _lastFrameUptime = ProcessInfo.processInfo.systemUptime
    private var _isBackedOff = false

    private var session: AVCaptureSession?
    private var backoff = 1.0
    private var restartPending = false
    private var watchdog: DispatchSourceTimer?
    private var tickN = 0
    private var firstFrameLogged = false

    var profile: Profile {
        lock.lock()
        let ov = _overrideProfile
        lock.unlock()
        return ov ?? Profile.fromSettings()
    }

    func stats() -> (frames: Int, drops: Int) {
        lock.lock(); defer { lock.unlock() }
        return (_totalFrames, _dropCount)
    }

    func takeFPS() -> Double {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock(); defer { lock.unlock() }
        let dt = now - _lastFPSRead
        let f = dt > 0 ? Double(_frameCount) / dt : 0
        _frameCount = 0
        _lastFPSRead = now
        return f
    }

    func start() {
        Log.w("authStatus=\(AVCaptureDevice.authorizationStatus(for: .video).rawValue) (3=authorized) ios=\(UIDevice.current.systemVersion)")
        AVCaptureDevice.requestAccess(for: .video) { [weak self] ok in
            guard let self = self else { return }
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
            Log.w("interruption ended"); self?.scheduleRestart("interruption ended")
        }

        let t = DispatchSource.makeTimerSource(queue: ctrlQ)
        t.schedule(deadline: .now() + 5, repeating: 5)
        t.setEventHandler { [weak self] in
            guard let s = self else { return }
            guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return }
            let now = ProcessInfo.processInfo.systemUptime
            s.lock.lock()
            let sinceFrame = now - s._lastFrameUptime
            let frames = s._totalFrames
            let drops = s._dropCount
            s.lock.unlock()

            if let ss = s.session {
                s.tickN += 1
                if s.tickN % 12 == 0 {
                    Log.w("diag: running=\(ss.isRunning) interrupted=\(ss.isInterrupted) frames=\(frames) drops=\(drops)")
                }
            }
            if sinceFrame > Double(max(5, Settings.int("cam.watchdog"))) {
                s.scheduleRestart("watchdog: no frames")
            }
        }
        t.resume()
        watchdog = t
    }

    func apply(_ p: Profile?) {
        ctrlQ.async {
            self.lock.lock(); self._overrideProfile = p; self.lock.unlock()
            Log.w("profile override=\(p != nil)")
            self.build()
        }
    }

    func reload() {
        ctrlQ.async {
            Log.w("reload")
            self.backoff = 1
            self.lock.lock(); self._isBackedOff = false; self.lock.unlock()
            self.build()
        }
    }

    private func scheduleRestart(_ reason: String) {
        ctrlQ.async {
            guard !self.restartPending else { return }
            self.restartPending = true
            Status.lastError = reason
            Log.w("restart in \(self.backoff)s: \(reason)")
            let d = self.backoff
            self.backoff = min(self.backoff * 2, 60)
            self.lock.lock(); self._isBackedOff = true; self.lock.unlock()
            self.ctrlQ.asyncAfter(deadline: .now() + d) { [weak self] in
                guard let s = self else { return }
                s.restartPending = false
                s.build()
            }
        }
    }

    private func pickDevice(preferred: AVCaptureDevice.Position) -> AVCaptureDevice? {
        if let d = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: preferred) {
            return d
        }
        let alt: AVCaptureDevice.Position = preferred == .front ? .back : .front
        return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: alt)
    }

    private func build() {
        session?.stopRunning(); session = nil
        let prof = profile
        let s = AVCaptureSession()
        s.automaticallyConfiguresApplicationAudioSession = false
        s.beginConfiguration()
        if s.canSetSessionPreset(prof.preset) {
            s.sessionPreset = prof.preset
        } else {
            s.sessionPreset = .hd1280x720
        }

        guard let dev = pickDevice(preferred: prof.position),
              let inp = try? AVCaptureDeviceInput(device: dev),
              s.canAddInput(inp) else {
            s.commitConfiguration()
            scheduleRestart("camera/input unavailable")
            return
        }
        s.addInput(inp)

        let out = AVCaptureVideoDataOutput()
        out.alwaysDiscardsLateVideoFrames = true
        // NV12 (420v) is native hardware YUV for VideoToolbox H.264 — zero color conversion overhead
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)]
        guard s.canAddOutput(out) else {
            s.commitConfiguration()
            scheduleRestart("cannot add output")
            return
        }
        s.addOutput(out)
        out.setSampleBufferDelegate(self, queue: frameQ)
        s.commitConfiguration()

        configureFPS(dev, targetFPS: prof.fps)

        s.startRunning()
        session = s
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        _lastFrameUptime = now
        lock.unlock()
        firstFrameLogged = false
        let posName = dev.position == .back ? "back" : "front"
        Log.w("session started pos=\(posName) preset=\(s.sessionPreset.rawValue) fps=\(prof.fps) running=\(s.isRunning)")
        DispatchQueue.main.async { self.onSession?(s) }
    }

    private func configureFPS(_ dev: AVCaptureDevice, targetFPS: Int) {
        guard let range = dev.activeFormat.videoSupportedFrameRateRanges.max(by: { $0.maxFrameRate < $1.maxFrameRate }) else { return }
        var dur = CMTime(value: 1, timescale: CMTimeScale(max(1, targetFPS)))
        if dur < range.minFrameDuration { dur = range.minFrameDuration }
        if dur > range.maxFrameDuration { dur = range.maxFrameDuration }
        do {
            try dev.lockForConfiguration()
            dev.activeVideoMinFrameDuration = dur
            dev.activeVideoMaxFrameDuration = dur
            dev.unlockForConfiguration()
        } catch {
            Log.w("lockForConfiguration failed: \(error)")
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if !firstFrameLogged { firstFrameLogged = true; Log.w("didOutput: FIRST FRAME") }
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        _lastFrameUptime = now
        _frameCount += 1
        _totalFrames += 1
        let resetBackoff = _isBackedOff
        if resetBackoff { _isBackedOff = false }
        lock.unlock()
        if resetBackoff { ctrlQ.async { self.backoff = 1 } }
        onFrame?(sampleBuffer)
    }

    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        lock.lock()
        _dropCount += 1
        let dc = _dropCount
        lock.unlock()
        if dc <= 3 || dc % 100 == 0 { Log.w("frame dropped (total=\(dc))") }
    }
}
