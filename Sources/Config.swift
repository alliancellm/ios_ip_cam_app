import Foundation
import AVFoundation

enum Config {
    static let docsDir: String = NSHomeDirectory() + "/Documents"
    static let hlsDir: String = docsDir + "/hls"
    static let recDir: String = docsDir + "/recordings"
    static let logDir: String = docsDir

    static var maxDays: Int { max(1, Settings.int("store.days")) }
    static var maxBytes: Int64 { Int64(max(1, Settings.int("store.gb"))) * 1_073_741_824 }

    static func ensureDirs() {
        let fm = FileManager.default
        for d in [hlsDir, recDir, logDir] {
            try? fm.createDirectory(atPath: d, withIntermediateDirectories: true)
        }
    }
}

enum DateFmt {
    private static let lock = NSLock()
    private static let posix = Locale(identifier: "en_US_POSIX")
    private static let greg = Calendar(identifier: .gregorian)

    private static let fileDF: DateFormatter = {
        let d = DateFormatter()
        d.locale = posix
        d.calendar = greg
        d.dateFormat = "yyyyMMdd_HHmmss"
        return d
    }()

    private static let logDF: DateFormatter = {
        let d = DateFormatter()
        d.locale = posix
        d.calendar = greg
        d.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return d
    }()

    private static let isoDF: ISO8601DateFormatter = {
        let d = ISO8601DateFormatter()
        return d
    }()

    static func fileStamp(_ date: Date = Date()) -> String {
        lock.lock(); defer { lock.unlock() }
        return fileDF.string(from: date)
    }

    static func logStamp(_ date: Date = Date()) -> String {
        lock.lock(); defer { lock.unlock() }
        return logDF.string(from: date)
    }

    static func isoStamp(_ date: Date = Date()) -> String {
        lock.lock(); defer { lock.unlock() }
        return isoDF.string(from: date)
    }
}

struct Profile {
    let w: Int, h: Int, fps: Int
    let preset: AVCaptureSession.Preset
    let position: AVCaptureDevice.Position

    static func lo() -> Profile {
        let pos: AVCaptureDevice.Position = Settings.str("cam.pos") == "back" ? .back : .front
        return Profile(w: 640, h: 480, fps: 15, preset: .vga640x480, position: pos)
    }

    static func fromSettings() -> Profile {
        let fps = min(30, max(1, Settings.int("cam.fps")))
        let pos: AVCaptureDevice.Position = Settings.str("cam.pos") == "back" ? .back : .front
        switch Settings.str("cam.preset") {
        case "1080p": return Profile(w: 1920, h: 1080, fps: fps, preset: .hd1920x1080, position: pos)
        case "480p": return Profile(w: 640, h: 480, fps: fps, preset: .vga640x480, position: pos)
        case "288p": return Profile(w: 352, h: 288, fps: fps, preset: .cif352x288, position: pos)
        default: return Profile(w: 1280, h: 720, fps: fps, preset: .hd1280x720, position: pos)
        }
    }
}

enum Status {
    private static let lock = NSLock()
    private static var _lastError = ""
    static var lastError: String {
        get { lock.lock(); defer { lock.unlock() }; return _lastError }
        set { lock.lock(); _lastError = newValue; lock.unlock() }
    }
}

enum Log {
    static let path: String = {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: Config.logDir, withIntermediateDirectories: true)
        return Config.logDir + "/camapp.log"
    }()

    private static let q = DispatchQueue(label: "log", qos: .utility)
    private static var handle: FileHandle?
    private static var writtenBytes: UInt64 = 0
    private static let maxBytes: UInt64 = 2_000_000

    static func w(_ s: String) {
        let line = "\(DateFmt.logStamp()) \(s)\n"
        q.async {
            let fm = FileManager.default
            if handle == nil {
                if !fm.fileExists(atPath: path) { fm.createFile(atPath: path, contents: nil) }
                handle = FileHandle(forWritingAtPath: path)
                writtenBytes = (try? handle?.seekToEnd()) ?? 0
            }
            if writtenBytes > maxBytes {
                try? handle?.close(); handle = nil
                try? fm.removeItem(atPath: path + ".1")
                try? fm.moveItem(atPath: path, toPath: path + ".1")
                fm.createFile(atPath: path, contents: nil)
                handle = FileHandle(forWritingAtPath: path)
                writtenBytes = 0
            }
            guard let data = line.data(using: .utf8), let h = handle else { return }
            do {
                try h.write(contentsOf: data)
                writtenBytes += UInt64(data.count)
            } catch {
                try? h.close(); handle = nil
            }
        }
    }
}
