import UIKit
import AVFoundation

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    let cam = CameraManager(), rec = SegmentRecorder(), hls = HLSWriter(), store = StorageManager(), frag = FragmentRecorder(), api = ApiServer()
    var reporter: StatusReporter!
    var savedBrightness: CGFloat = 0.5
    var recOn = true, hlsOn = true, sepRec = false, sharedRec = true
    var previewTimer: Timer?
    var preview: AVCaptureVideoPreviewLayer?
    let vc = UIViewController()
    let stat = UILabel()
    var dimTimer: Timer?

    func application(_ app: UIApplication, didFinishLaunchingWithOptions o: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        Config.ensureDirs()
        Log.w("=== launch === log=\(Log.path)")
        let w = UIWindow(frame: UIScreen.main.bounds)
        vc.view.backgroundColor = .black
        stat.frame = CGRect(x: 10, y: 50, width: vc.view.bounds.width - 20, height: 90)
        stat.numberOfLines = 0; stat.textColor = .green
        stat.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        stat.autoresizingMask = [.flexibleWidth]
        vc.view.addSubview(stat)
        let gear = UIButton(type: .system)
        gear.setTitle("⚙ Ayarlar", for: .normal)
        gear.backgroundColor = UIColor(white: 0.2, alpha: 0.8)
        gear.layer.cornerRadius = 8
        gear.frame = CGRect(x: vc.view.bounds.width - 120, y: vc.view.bounds.height - 70, width: 110, height: 44)
        gear.autoresizingMask = [.flexibleLeftMargin, .flexibleTopMargin]
        gear.addTarget(self, action: #selector(openSettings), for: .touchUpInside)
        vc.view.addSubview(gear)
        vc.view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(wake)))
        w.rootViewController = vc; w.makeKeyAndVisible(); window = w

        savedBrightness = UIScreen.main.brightness
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            UIScreen.main.brightness = self?.savedBrightness ?? 0.5
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.applyDim()
        }
        cam.onSession = { [weak self] sess in self?.attachPreview(sess) }
        cam.onFrame = { [weak self] sb in
            guard let s = self else { return }
            if s.sepRec { s.rec.append(sb) }
            if s.hlsOn || s.sharedRec { s.hls.append(sb) }
        }
        applyFlags()
        store.start(); cam.start()
        reporter = StatusReporter(cam: cam, hls: hls, recName: { [weak self] in self?.currentRecFile() ?? "" }); reporter.start()
        api.onApply = { [weak self] in self?.applyAll() }; api.start()
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let s = self, !s.stat.isHidden else { return }
            let p = s.cam.profile
            s.stat.text = "frames=\(s.cam.totalFrames) drops=\(s.cam.dropCount)\n\(p.w)x\(p.h)@\(p.fps)\nlog=\(Log.path)\nrec=\(s.currentRecFile())"
        }
        return true
    }

    func attachPreview(_ sess: AVCaptureSession) {
        preview?.removeFromSuperlayer(); preview = nil
        guard Settings.bool("cam.preview") else { return }
        let l = AVCaptureVideoPreviewLayer(session: sess)
        l.frame = vc.view.bounds; l.videoGravity = .resizeAspect
        vc.view.layer.insertSublayer(l, at: 0); preview = l
        armPreviewHide()
    }

    func applyFlags() {
        recOn = Settings.bool("rec.enabled"); hlsOn = Settings.bool("hls.enabled")
        let separate = Settings.str("rec.mode") == "separate"
        sepRec = recOn && separate; sharedRec = recOn && !separate
        hls.configure(writeHLS: hlsOn, sink: sharedRec ? frag : nil)
        UIApplication.shared.isIdleTimerDisabled = Settings.bool("pwr.idle")
        applyDim()
    }
    func applyDim() { UIScreen.main.brightness = Settings.bool("pwr.dim") ? 0 : savedBrightness }

    @objc func wake() {
        setPreview(true); armPreviewHide()
        UIScreen.main.brightness = savedBrightness
        dimTimer?.invalidate()
        if Settings.bool("pwr.dim") { dimTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: false) { [weak self] _ in self?.applyDim() } }
    }

    @objc func openSettings() {
        UIScreen.main.brightness = savedBrightness
        let s = SettingsViewController()
        s.onApply = { [weak self] in self?.applyAll() }
        let nav = UINavigationController(rootViewController: s)
        nav.presentationController?.delegate = nil
        vc.present(nav, animated: true)
    }

    func currentRecFile() -> String { sharedRec ? frag.currentFile : rec.currentFile }

    func armPreviewHide() {
        previewTimer?.invalidate()
        let n = Settings.int("cam.previewsec")
        guard n > 0 else { return }
        previewTimer = Timer.scheduledTimer(withTimeInterval: Double(n), repeats: false) { [weak self] _ in self?.setPreview(false) }
    }
    func setPreview(_ on: Bool) {
        preview?.isHidden = !on; preview?.connection?.isEnabled = on; stat.isHidden = !on
    }

    func applyAll() {
        Config.ensureDirs()
        applyFlags()
        cam.reload(); rec.restart(); hls.restart()
        Log.w("settings applied")
    }

    func applicationWillTerminate(_ app: UIApplication) { UIScreen.main.brightness = savedBrightness }
}
