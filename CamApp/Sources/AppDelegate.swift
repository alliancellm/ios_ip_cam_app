import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    let cam = CameraManager(), rec = SegmentRecorder(), hls = HLSWriter(), store = StorageManager()
    var reporter: StatusReporter!
    var savedBrightness: CGFloat = 0.5

    func application(_ app: UIApplication, didFinishLaunchingWithOptions o: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        Config.ensureDirs()
        Log.w("=== launch ===")
        let w = UIWindow(frame: UIScreen.main.bounds)
        let vc = UIViewController(); vc.view.backgroundColor = .black
        let l = UILabel(frame: vc.view.bounds); l.text = "CamApp"; l.textColor = UIColor(white: 0.15, alpha: 1)
        l.textAlignment = .center; vc.view.addSubview(l)
        w.rootViewController = vc; w.makeKeyAndVisible(); window = w

        app.isIdleTimerDisabled = true
        savedBrightness = UIScreen.main.brightness
        UIScreen.main.brightness = 0
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            UIScreen.main.brightness = self?.savedBrightness ?? 0.5
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            UIScreen.main.brightness = 0
        }
        cam.onFrame = { [rec, hls] sb in rec.append(sb); hls.append(sb) }
        store.start(); cam.start()
        reporter = StatusReporter(cam: cam, rec: rec, hls: hls); reporter.start()
        return true
    }

    func applicationWillTerminate(_ app: UIApplication) { UIScreen.main.brightness = savedBrightness }
}
