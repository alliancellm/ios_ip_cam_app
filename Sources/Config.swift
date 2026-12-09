import Foundation
import AVFoundation

enum Config {
    static var hlsDir: String { NSHomeDirectory() + "/Documents/hls" }
    static var recDir: String { NSHomeDirectory() + "/Documents/recordings" }
    static var logDir: String { NSHomeDirectory() + "/Documents" }
    static var maxDays: Int { Settings.int("store.days") }
    static var maxBytes: Int64 { Int64(Settings.int("store.gb")) * 1_073_741_824 }
    static func ensureDirs() {
        for d in [hlsDir, recDir, logDir] {
            try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        }
    }
}

struct Profile {
    let w: Int, h: Int, fps: Int
    let preset: AVCaptureSession.Preset
    static let lo = Profile(w: 640, h: 480, fps: 15, preset: .vga640x480)
    static func fromSettings() -> Profile {
        let fps = min(30, max(1, Settings.int("cam.fps")))
        switch Settings.str("cam.preset") {
        case "1080p": return Profile(w: 1920, h: 1080, fps: fps, preset: .hd1920x1080)
        case "480p": return Profile(w: 640, h: 480, fps: fps, preset: .vga640x480)
        case "288p": return Profile(w: 352, h: 288, fps: fps, preset: .cif352x288)
        default: return Profile(w: 1280, h: 720, fps: fps, preset: .hd1280x720)
        }
    }
}

enum Status { static var lastError = "" }

enum Log {
    static let path: String = {
        try? FileManager.default.createDirectory(atPath: Config.logDir, withIntermediateDirectories: true)
        if FileManager.default.isWritableFile(atPath: Config.logDir) { return Config.logDir + "/camapp.log" }
        let docs = NSHomeDirectory() + "/Documents"
        try? FileManager.default.createDirectory(atPath: docs, withIntermediateDirectories: true)
        return docs + "/camapp.log"
    }()
    static let q = DispatchQueue(label: "log")
    static let df: DateFormatter = { let d = DateFormatter(); d.dateFormat = "yyyy-MM-dd HH:mm:ss"; return d }()
    static func w(_ s: String) {
        q.async {
            let fm = FileManager.default
            if let a = try? fm.attributesOfItem(atPath: path), (a[.size] as? Int ?? 0) > 2_000_000 {
                try? fm.removeItem(atPath: path + ".1")
                try? fm.moveItem(atPath: path, toPath: path + ".1")
            }
            if !fm.fileExists(atPath: path) { fm.createFile(atPath: path, contents: nil) }
            if let h = FileHandle(forWritingAtPath: path) {
                h.seekToEndOfFile()
                h.write("\(df.string(from: Date())) \(s)\n".data(using: .utf8)!)
                try? h.close()
            }
        }
    }
}
