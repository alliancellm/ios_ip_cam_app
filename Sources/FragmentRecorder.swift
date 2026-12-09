import Foundation

/// HLS kodlayıcısının ürettiği fMP4 parçalarını (init + media) arka arkaya yazarak MP4 kaydı yapar.
/// Tek kodlayıcı = yaklaşık yarı CPU/enerji. Tüm çağrılar HLSWriter kuyruğundan gelir.
/// DOĞRULA: birleşik fMP4 dosyasının tarayıcı/ffprobe'da oynaması (olmazsa Ayarlar'dan rec.mode=separate).
final class FragmentRecorder {
    private var initData: Data?
    private var handle: FileHandle?
    private var tmpPath = "", finalPath = ""
    private var secs = 0.0
    private(set) var currentFile = ""

    func gotInit(_ d: Data) { closeFile(); initData = d }

    func gotSegment(_ d: Data, dur: Double) {
        if handle == nil { open() }
        guard let h = handle else { return }
        do { try h.write(contentsOf: d) }
        catch { Status.lastError = "rec write: \(error)"; Log.w(Status.lastError); closeFile(); return }
        secs += dur
        if secs >= Double(max(6, Settings.int("rec.segsec"))) { closeFile() }
    }

    private func open() {
        guard let i = initData else { return }
        let df = DateFormatter(); df.dateFormat = "yyyyMMdd_HHmmss"
        let name = "cam_\(df.string(from: Date())).mp4"
        tmpPath = Config.recDir + "/tmp_" + name; finalPath = Config.recDir + "/" + name
        FileManager.default.createFile(atPath: tmpPath, contents: i)
        handle = FileHandle(forWritingAtPath: tmpPath)
        _ = try? handle?.seekToEnd()
        secs = 0; currentFile = name
        Log.w("recording (shared) -> \(name)")
    }

    func closeFile() {
        guard handle != nil else { return }
        try? handle?.close(); handle = nil
        try? FileManager.default.moveItem(atPath: tmpPath, toPath: finalPath)
        currentFile = ""
    }
}
