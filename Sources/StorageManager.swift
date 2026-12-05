import Foundation

final class StorageManager {
    private var timer: DispatchSourceTimer?
    private let q = DispatchQueue(label: "storage")

    func start() {
        recoverStaleTmp()
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 10, repeating: 300)
        t.setEventHandler { [weak self] in self?.cleanup() }
        t.resume(); timer = t
    }

    static func freeInfo() -> (free: Int64, total: Int64) {
        let a = try? FileManager.default.attributesOfFileSystem(forPath: Config.recDir)
        return ((a?[.systemFreeSize] as? Int64) ?? 0, (a?[.systemSize] as? Int64) ?? 1)
    }

    // Önceki çalışmadan kalan .tmp dosyalarını (fragmentli MP4) kurtarmayı dener. DOĞRULA: oynatılabilirlik.
    private func recoverStaleTmp() {
        let fm = FileManager.default
        for f in (try? fm.contentsOfDirectory(atPath: Config.recDir)) ?? [] where f.hasSuffix(".mp4.tmp") {
            let src = Config.recDir + "/" + f
            try? fm.moveItem(atPath: src, toPath: String(src.dropLast(4)))
        }
    }

    func cleanup() {
        let fm = FileManager.default
        var files: [(path: String, date: Date, size: Int64)] = []
        for f in (try? fm.contentsOfDirectory(atPath: Config.recDir)) ?? [] where f.hasSuffix(".mp4") {
            let p = Config.recDir + "/" + f
            if let a = try? fm.attributesOfItem(atPath: p) {
                files.append((p, (a[.modificationDate] as? Date) ?? Date(), (a[.size] as? Int64) ?? 0))
            }
        }
        files.sort { $0.date < $1.date }
        func drop(_ i: Int, _ why: String) { try? fm.removeItem(atPath: files[i].path); Log.w("deleted (\(why)) \(files[i].path)") }
        var removed = Set<Int>()
        let cutoff = Date().addingTimeInterval(-Double(Config.maxDays) * 86400)
        for (i, f) in files.enumerated() where f.date < cutoff { drop(i, "age"); removed.insert(i) }
        var total = files.enumerated().filter { !removed.contains($0.offset) }.reduce(Int64(0)) { $0 + $1.element.size }
        for (i, f) in files.enumerated() where !removed.contains(i) && total > Config.maxBytes {
            drop(i, "quota"); removed.insert(i); total -= f.size
        }
        var fi = StorageManager.freeInfo()
        if Double(fi.free) / Double(fi.total) < 0.10 {
            for (i, _) in files.enumerated() where !removed.contains(i) && i < files.count - 2 {
                drop(i, "low disk"); removed.insert(i)
                fi = StorageManager.freeInfo()
                if Double(fi.free) / Double(fi.total) >= 0.12 { break }
            }
        }
    }
}
