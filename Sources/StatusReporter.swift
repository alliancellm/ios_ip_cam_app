import UIKit

final class StatusReporter {
    private let cam: CameraManager, hls: HLSWriter, recName: () -> String
    private let ioQ = DispatchQueue(label: "status.io", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var n = 0
    private var coolSince: TimeInterval?
    private var low = false

    init(cam: CameraManager, hls: HLSWriter, recName: @escaping () -> String) {
        self.cam = cam
        self.hls = hls
        self.recName = recName
    }

    func start() {
        DispatchQueue.main.async { UIDevice.current.isBatteryMonitoringEnabled = true }
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + 5, repeating: 5)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    func syncThermal() {
        DispatchQueue.main.async {
            if self.low && !Settings.bool("pwr.thermal") {
                self.low = false
                self.coolSince = nil
                self.cam.apply(nil)
            }
        }
    }

    private static func thermalName(_ s: ProcessInfo.ThermalState) -> String {
        switch s {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    private static func batteryStateName(_ s: UIDevice.BatteryState) -> String {
        switch s {
        case .unplugged: return "unplugged"
        case .charging: return "charging"
        case .full: return "full"
        case .unknown: return "unknown"
        @unknown default: return "unknown"
        }
    }

    private func tick() {
        n += 1
        let dev = UIDevice.current
        let battRaw = dev.batteryLevel
        let battPct = battRaw >= 0 ? Int((battRaw * 100).rounded()) : -1
        let battState = dev.batteryState
        let bs = StatusReporter.batteryStateName(battState)
        let atFull = battState == .full || battRaw >= 0.999

        let thermal = ProcessInfo.processInfo.thermalState
        let tn = StatusReporter.thermalName(thermal)
        let curFile = recName()
        let shouldLog = (n % 12 == 0)

        // Thermal throttling check on main (lightweight)
        if !Settings.bool("pwr.thermal") {
            if low { low = false; coolSince = nil; cam.apply(nil) }
        } else if shouldLog {
            let now = ProcessInfo.processInfo.systemUptime
            if thermal == .serious || thermal == .critical {
                coolSince = nil
                if !low { low = true; cam.apply(Profile.lo()) }
            } else if low {
                if coolSince == nil { coolSince = now }
                if let cs = coolSince, now - cs > 600 && thermal == .nominal {
                    low = false
                    coolSince = nil
                    cam.apply(nil)
                }
            }
        }

        // Offload filesystem statfs + JSON serialization + atomic disk write off main thread
        ioQ.async { [weak self] in
            guard let s = self else { return }
            let fps = s.cam.takeFPS()
            let kbps = Double(s.hls.takeBytes()) * 8 / 5 / 1000
            let fi = StorageManager.freeInfo()
            let live = Date().timeIntervalSince(s.hls.lastSegmentAt) < 10
            let st = s.cam.stats()
            let prof = s.cam.profile
            let nowDate = Date()

            let json: [String: Any] = [
                "updated": DateFmt.isoStamp(nowDate),
                "ts": Int(nowDate.timeIntervalSince1970),
                "live": live,
                "recording": !curFile.isEmpty,
                "currentFile": curFile,
                "docRoot": Config.docsDir,
                "recMode": Settings.str("rec.mode"),
                "fps": (fps * 10).rounded() / 10,
                "hlsKbps": Int(kbps),
                "frames": st.frames,
                "drops": st.drops,
                "diskFreeBytes": fi.free,
                "diskFreePct": Int(100 * Double(fi.free) / Double(fi.total)),
                "batteryLevel": battPct,
                "batteryState": bs,
                "chargeHook": ["atFull": atFull],
                "thermal": tn,
                "profile": "\(prof.w)x\(prof.h)@\(prof.fps)",
                "lastError": Status.lastError
            ]
            if let d = try? JSONSerialization.data(withJSONObject: json) {
                try? d.write(to: URL(fileURLWithPath: Config.hlsDir + "/status.json"), options: .atomic)
            }
            if shouldLog {
                Log.w("fps=\(String(format: "%.1f", fps)) hls=\(Int(kbps))kbps thermal=\(tn) batt=\(battPct)% \(bs) free=\(fi.free / 1_048_576)MB")
            }
        }
    }
}
