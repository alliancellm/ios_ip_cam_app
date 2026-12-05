import Foundation
import AVFoundation

enum Config {
    static let hlsDir = "/var/jb/var/hls"
    static let recDir = "/var/jb/var/recordings/cam"
    static let logDir = "/var/jb/var/log"
    static var maxDays = 7
    static var maxBytes: Int64 = 20 * 1_073_741_824
    static let segmentSeconds = 60.0
    static func ensureDirs() {
        for d in [hlsDir, recDir, logDir] {
            try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        }
    }
}

struct Profile {
    let w: Int, h: Int, fps: Int
    let preset: AVCaptureSession.Preset
    static let hi = Profile(w: 1280, h: 720, fps: 30, preset: .hd1280x720)
    static let lo = Profile(w: 640, h: 480, fps: 15, preset: .vga640x480)
}

enum Status { static var lastError = "" }

enum Log {
    static let path = Config.logDir + "/camapp.log"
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
