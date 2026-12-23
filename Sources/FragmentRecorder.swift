import Foundation

/// Writes fMP4 fragments (init + media) produced by HLSWriter sequentially into MP4 recordings.
/// Single encoder = roughly half the CPU/power usage. All write calls come from HLSWriter's queue.
final class FragmentRecorder {
    private let lock = NSLock()
    private var initData: Data?
    private var handle: FileHandle?
    private var tmpPath = "", finalPath = ""
    private var secs = 0.0
    private var hasMedia = false
    private var _currentFile = ""

    var currentFile: String {
        lock.lock(); defer { lock.unlock() }
        return _currentFile
    }

    func gotInit(_ d: Data) {
        closeFile()
        initData = d
    }

    func gotSegment(_ d: Data, dur: Double) {
        if handle == nil { open() }
        guard let h = handle else { return }
        do {
            try h.write(contentsOf: d)
            hasMedia = true
        } catch {
            Status.lastError = "rec write: \(error)"
            Log.w(Status.lastError)
            closeFile()
            return
        }
        secs += dur
        if secs >= Double(max(6, Settings.int("rec.segsec"))) { closeFile() }
    }

    private func open() {
        guard let initBytes = initData else { return }
        let fm = FileManager.default
        let stamp = DateFmt.fileStamp()
        var name = "cam_\(stamp).mp4"
        var n = 1
        while fm.fileExists(atPath: Config.recDir + "/" + name) || fm.fileExists(atPath: Config.recDir + "/tmp_" + name) {
            name = "cam_\(stamp)_\(n).mp4"
            n += 1
        }
        tmpPath = Config.recDir + "/tmp_" + name
        finalPath = Config.recDir + "/" + name

        guard fm.createFile(atPath: tmpPath, contents: initBytes),
              let h = FileHandle(forWritingAtPath: tmpPath) else {
            Status.lastError = "rec open failed: \(name)"
            Log.w(Status.lastError)
            return
        }
        _ = try? h.seekToEnd()
        handle = h
        secs = 0
        hasMedia = false
        lock.lock(); _currentFile = name; lock.unlock()
        Log.w("recording (shared) -> \(name)")
    }

    func closeFile() {
        guard let h = handle else { return }
        try? h.close()
        handle = nil
        let fm = FileManager.default
        if hasMedia {
            try? fm.moveItem(atPath: tmpPath, toPath: finalPath)
        } else {
            try? fm.removeItem(atPath: tmpPath)
        }
        hasMedia = false
        lock.lock(); _currentFile = ""; lock.unlock()
    }
}
