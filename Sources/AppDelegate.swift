import UIKit
import AVFoundation

private final class RootViewController: UIViewController {
    weak var previewLayer: AVCaptureVideoPreviewLayer?
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }
}

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    let cam = CameraManager(), rec = SegmentRecorder(), hls = HLSWriter()
    let store = StorageManager(), frag = FragmentRecorder(), api = ApiServer()
    var reporter: StatusReporter!

    private let flagLock = NSLock()
    private var _recOn = true, _hlsOn = true, _sepRec = false, _sharedRec = true

    private var savedBrightness: CGFloat = 0.5
    private var settingsOpen = false
    private var previewTimer: Timer?
    private var dimTimer: Timer?
    private var uiTimer: Timer?
    private var preview: AVCaptureVideoPreviewLayer?
    private let vc = RootViewController()
    private let stat = UILabel()

    func application(_ app: UIApplication, didFinishLaunchingWithOptions o: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        Config.ensureDirs()
        Log.w("=== launch === log=\(Log.path)")

        let w = UIWindow(frame: UIScreen.main.bounds)
        vc.view.backgroundColor = .black
        stat.frame = CGRect(x: 10, y: 50, width: vc.view.bounds.width - 20, height: 90)
        stat.numberOfLines = 0
        stat.textColor = .green
        stat.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        stat.autoresizingMask = [.flexibleWidth]
        vc.view.addSubview(stat)

        let gear = UIButton(type: .system)
        gear.setTitle("⚙ Settings", for: .normal)
        gear.backgroundColor = UIColor(white: 0.2, alpha: 0.8)
        gear.layer.cornerRadius = 8
        gear.frame = CGRect(x: vc.view.bounds.width - 120, y: vc.view.bounds.height - 70, width: 110, height: 44)
        gear.autoresizingMask = [.flexibleLeftMargin, .flexibleTopMargin]
        gear.addTarget(self, action: #selector(openSettings), for: .touchUpInside)
        vc.view.addSubview(gear)
        vc.view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(wake)))
        w.rootViewController = vc
        w.makeKeyAndVisible()
        window = w

        let curB = UIScreen.main.brightness
        savedBrightness = curB < 0.05 ? 0.5 : curB

        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            UIScreen.main.brightness = self?.savedBrightness ?? 0.5
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let s = self, !s.settingsOpen else { return }
            s.applyDim()
        }

        cam.onSession = { [weak self] sess in self?.attachPreview(sess) }
        cam.onFrame = { [weak self] sb in
            guard let s = self else { return }
            s.flagLock.lock()
            let sep = s._sepRec
            let feedHLS = s._hlsOn || s._sharedRec
            s.flagLock.unlock()
            if sep { s.rec.append(sb) }
            if feedHLS { s.hls.append(sb) }
        }

        hls.cleanStaleFiles()
        applyFlags()
        store.start()
        cam.start()
        reporter = StatusReporter(cam: cam, hls: hls, recName: { [weak self] in self?.currentRecFile() ?? "" })
        reporter.start()
        api.onApply = { [weak self] in self?.applyAll() }
        api.start()

        startUITimer()
        return true
    }

    private func attachPreview(_ sess: AVCaptureSession) {
        preview?.removeFromSuperlayer()
        preview = nil
        vc.previewLayer = nil
        guard Settings.bool("cam.preview") else {
            armPreviewHide()
            return
        }
        let l = AVCaptureVideoPreviewLayer(session: sess)
        l.frame = vc.view.bounds
        l.videoGravity = .resizeAspect
        vc.view.layer.insertSublayer(l, at: 0)
        preview = l
        vc.previewLayer = l
        if stat.isHidden {
            l.isHidden = true
            l.connection?.isEnabled = false
        } else {
            armPreviewHide()
        }
    }

    private func applyFlags() {
        let recOn = Settings.bool("rec.enabled")
        let hlsOn = Settings.bool("hls.enabled")
        let separate = Settings.str("rec.mode") == "separate"
        let sepRec = recOn && separate
        let sharedRec = recOn && !separate

        flagLock.lock()
        _recOn = recOn; _hlsOn = hlsOn; _sepRec = sepRec; _sharedRec = sharedRec
        flagLock.unlock()

        hls.configure(writeHLS: hlsOn, sink: sharedRec ? frag : nil)
        UIApplication.shared.isIdleTimerDisabled = Settings.bool("pwr.idle")
        if !settingsOpen { applyDim() }
    }

    private func applyDim() {
        UIScreen.main.brightness = Settings.bool("pwr.dim") ? 0 : savedBrightness
    }

    @objc private func wake() {
        setPreview(true)
        armPreviewHide()
        UIScreen.main.brightness = savedBrightness
        dimTimer?.invalidate()
        if Settings.bool("pwr.dim") {
            dimTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: false) { [weak self] _ in
                guard let s = self, !s.settingsOpen else { return }
                s.applyDim()
            }
        }
    }

    @objc private func openSettings() {
        settingsOpen = true
        dimTimer?.invalidate()
        previewTimer?.invalidate()
        UIScreen.main.brightness = savedBrightness

        let s = SettingsViewController()
        s.onApply = { [weak self] in self?.applyAll() }
        s.onClose = { [weak self] in
            guard let self = self else { return }
            self.settingsOpen = false
            self.applyDim()
            self.armPreviewHide()
        }
        let nav = UINavigationController(rootViewController: s)
        vc.present(nav, animated: true)
    }

    private func currentRecFile() -> String {
        flagLock.lock()
        let shared = _sharedRec
        flagLock.unlock()
        return shared ? frag.currentFile : rec.currentFile
    }

    private func armPreviewHide() {
        previewTimer?.invalidate()
        guard !settingsOpen else { return }
        let n = Settings.int("cam.previewsec")
        guard n > 0 else { return }
        previewTimer = Timer.scheduledTimer(withTimeInterval: Double(n), repeats: false) { [weak self] _ in
            self?.setPreview(false)
        }
    }

    private func setPreview(_ on: Bool) {
        preview?.isHidden = !on
        preview?.connection?.isEnabled = on
        stat.isHidden = !on
        if on { startUITimer() } else { stopUITimer() }
    }

    private func startUITimer() {
        stopUITimer()
        updateHUD()
        uiTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.updateHUD()
        }
    }

    private func stopUITimer() {
        uiTimer?.invalidate()
        uiTimer = nil
    }

    private func updateHUD() {
        guard !stat.isHidden else { stopUITimer(); return }
        let p = cam.profile
        let st = cam.stats()
        let pos = p.position == .back ? "back" : "front"
        stat.text = "frames=\(st.frames) drops=\(st.drops)\n\(p.w)x\(p.h)@\(p.fps) (\(pos))\nlog=\(Log.path)\nrec=\(currentRecFile())"
    }

    private func applyAll() {
        Config.ensureDirs()
        applyFlags()
        reporter.syncThermal()
        cam.reload()
        rec.restart()
        hls.restart()
        Log.w("settings applied")
    }

    func applicationWillTerminate(_ app: UIApplication) {
        UIScreen.main.brightness = savedBrightness
    }
}
