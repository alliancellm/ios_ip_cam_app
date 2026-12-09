import UIKit

final class StatusReporter {
    private let cam: CameraManager, hls: HLSWriter, recName: () -> String
    private static let iso = ISO8601DateFormatter()
    private var timer: DispatchSourceTimer?
    private var n = 0, fps = 0.0, kbps = 0.0
    private var coolSince: Date?
    private var low = false

    init(cam: CameraManager, hls: HLSWriter, recName: @escaping () -> String) { self.cam = cam; self.hls = hls; self.recName = recName }

    func start() {
        DispatchQueue.main.async { UIDevice.current.isBatteryMonitoringEnabled = true }
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + 5, repeating: 5)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume(); timer = t
    }

    private func tick() {
        n += 1
        fps = cam.takeFPS()
        kbps = Double(hls.takeBytes()) * 8 / 5 / 1000
        let dev = UIDevice.current
        let thermal = ProcessInfo.processInfo.thermalState
        let tn = ["nominal", "fair", "serious", "critical"][thermal.rawValue]
        let bs = ["unknown", "unplugged", "charging", "full"][dev.batteryState.rawValue]
        let fi = StorageManager.freeInfo()
        let live = Date().timeIntervalSince(hls.lastSegmentAt) < 10
        let json: [String: Any] = [
            "updated": StatusReporter.iso.string(from: Date()),
            "ts": Int(Date().timeIntervalSince1970),
            "live": live, "recording": !recName().isEmpty, "currentFile": recName(), "docRoot": NSHomeDirectory() + "/Documents", "recMode": Settings.str("rec.mode"),
            "fps": (fps * 10).rounded() / 10, "hlsKbps": Int(kbps),
            "diskFreeBytes": fi.free, "diskFreePct": Int(100 * Double(fi.free) / Double(fi.total)),
            "batteryLevel": Int(dev.batteryLevel * 100), "batteryState": bs,
            "chargeHook": ["atFull": dev.batteryState == .full || dev.batteryLevel >= 0.999], // harici zamanlayıcı/tweak okuyabilir
            "thermal": tn, "profile": "\(cam.profile.w)x\(cam.profile.h)@\(cam.profile.fps)",
            "lastError": Status.lastError]
        if let d = try? JSONSerialization.data(withJSONObject: json) {
            try? d.write(to: URL(fileURLWithPath: Config.hlsDir + "/status.json"), options: .atomic)
        }
        guard n % 12 == 0 else { return }
        Log.w("fps=\(String(format: "%.1f", fps)) hls=\(Int(kbps))kbps thermal=\(tn) batt=\(Int(dev.batteryLevel * 100))% \(bs) free=\(fi.free / 1_048_576)MB")
        if thermal.rawValue >= ProcessInfo.ThermalState.serious.rawValue {
            coolSince = nil
            if Settings.bool("pwr.thermal") && !low { low = true; cam.apply(.lo) }
        } else if low {
            if coolSince == nil { coolSince = Date() }
            if Date().timeIntervalSince(coolSince!) > 600 && thermal == .nominal { low = false; cam.apply(nil) }
        }
    }
}
