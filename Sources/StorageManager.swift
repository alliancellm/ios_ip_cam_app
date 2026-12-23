import Foundation

final class StorageManager {
    private var timer: DispatchSourceTimer?
    private let q = DispatchQueue(label: "storage", qos: .utility)

    func start() {
        q.async { self.recoverStaleTmp() }
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 30, repeating: 900) // 15 dk
        t.setEventHandler { [weak self] in self?.cleanup() }
        t.resume()
        timer = t
    }

    static func freeInfo() -> (free: Int64, total: Int64) {
        let a = try? FileManager.default.attributesOfFileSystem(forPath: Config.recDir)
        return ((a?[.systemFreeSize] as? Int64) ?? 0, max(1, (a?[.systemSize] as? Int64) ?? 1))
    }

    /// Dosya adları cam_yyyyMMdd_HHmmss olduğundan alfabetik sıra = kronolojik sıra; yaş için stat gerekmez.
    static func cutoffName(days: Int) -> String {
        "cam_" + DateFmt.fileStamp(Date().addingTimeInterval(-Double(max(0, days)) * 86400))
    }

    // Çökme/kapanma sonrası kalan tmp_ dosyaları (fMP4 olduğundan kısmen oynatılabilir) kurtarılır; boşsa silinir.
    private func recoverStaleTmp() {
        let fm = FileManager.default
        for f in (try? fm.contentsOfDirectory(atPath: Config.recDir)) ?? [] where f.hasPrefix("tmp_") && f.hasSuffix(".mp4") {
            let src = Config.recDir + "/" + f
            let size = (try? fm.attributesOfItem(atPath: src)[.size] as? Int64) ?? 0
            if size < 1024 {
                try? fm.removeItem(atPath: src)
                continue
            }
            let dst = Config.recDir + "/" + String(f.dropFirst(4))
            if fm.fileExists(atPath: dst) {
                try? fm.removeItem(atPath: src)
            } else {
                try? fm.moveItem(atPath: src, toPath: dst)
            }
        }
    }

    func cleanup() {
        let fm = FileManager.default
        let url = URL(fileURLWithPath: Config.recDir)
        guard let items = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) else { return }
        var files = items.filter { $0.pathExtension == "mp4" && !$0.lastPathComponent.hasPrefix("tmp_") }
            .map { (url: $0, size: Int64((try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)) }
        files.sort { $0.url.lastPathComponent < $1.url.lastPathComponent }
        var total = files.reduce(Int64(0)) { $0 + $1.size }
        var i = 0

        func drop(_ why: String) {
            try? fm.removeItem(at: files[i].url)
            total -= files[i].size
            Log.w("deleted (\(why)) \(files[i].url.lastPathComponent)")
            i += 1
        }

        let cut = StorageManager.cutoffName(days: Config.maxDays)
        while i < files.count, files[i].url.lastPathComponent < cut { drop("age") }
        while i < files.count, total > Config.maxBytes { drop("quota") }

        var fi = StorageManager.freeInfo()
        if Double(fi.free) / Double(fi.total) < 0.10 {
            while i < files.count - 2 {
                drop("low disk")
                fi = StorageManager.freeInfo()
                if Double(fi.free) / Double(fi.total) >= 0.12 { break }
            }
        }
    }
}
