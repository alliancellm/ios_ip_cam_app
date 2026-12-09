import Foundation

enum Kind { case bool, int, text, choice([String]) }
struct Item { let key: String; let title: String; let kind: Kind; let def: Any; let note: String }

enum Settings {
    static let sections: [(title: String, items: [Item])] = [
        ("Kamera", [
            Item(key: "cam.preset", title: "Çözünürlük", kind: .choice(["1080p", "720p", "480p", "288p"]), def: "720p", note: "Uygula ile devreye girer."),
            Item(key: "cam.fps", title: "FPS (1-30)", kind: .int, def: 30, note: "Düşük fps = daha az CPU ve ısı."),
            Item(key: "cam.preview", title: "Ekranda önizleme", kind: .bool, def: true, note: ""),
            Item(key: "cam.previewsec", title: "Önizleme otomatik gizlenme (sn, 0=hiç)", kind: .int, def: 30, note: "Gizlenince GPU yükü düşer; dokununca geri gelir."),
            Item(key: "cam.watchdog", title: "Watchdog (sn, min 5)", kind: .int, def: 30, note: "Bu süre kare gelmezse oturum yeniden kurulur.")]),
        ("Kayıt ve yayın", [
            Item(key: "rec.enabled", title: "MP4 kayıt", kind: .bool, def: true, note: ""),
            Item(key: "rec.mode", title: "Kayıt modu", kind: .choice(["shared", "separate"]), def: "shared", note: "shared: HLS kodlayıcısını paylaşır (yarı yük). separate: ayrı kodlayıcı."),
            Item(key: "rec.segsec", title: "Kayıt parça süresi (sn)", kind: .int, def: 60, note: "shared modda HLS segment katına yuvarlanır."),
            Item(key: "rec.kbps", title: "Kayıt bitrate (kbps, separate)", kind: .int, def: 1200, note: ""),
            Item(key: "rec.keyint", title: "Keyframe aralığı (sn, separate)", kind: .int, def: 2, note: ""),
            Item(key: "hls.enabled", title: "Canlı HLS yayını", kind: .bool, def: true, note: ""),
            Item(key: "hls.segsec", title: "HLS segment süresi (sn)", kind: .int, def: 2, note: ""),
            Item(key: "hls.window", title: "HLS pencere (segment, min 3)", kind: .int, def: 6, note: ""),
            Item(key: "hls.kbps", title: "HLS/shared kayıt bitrate (kbps)", kind: .int, def: 1200, note: "")]),
        ("Depolama", [
            Item(key: "store.days", title: "Saklama (gün)", kind: .int, def: 7, note: ""),
            Item(key: "store.gb", title: "Azami boyut (GB)", kind: .int, def: 20, note: "")]),
        ("Enerji ve dayanıklılık", [
            Item(key: "pwr.dim", title: "Ekran parlaklığını 0 yap", kind: .bool, def: true, note: "Ekrana dokununca 20 sn geri gelir."),
            Item(key: "pwr.idle", title: "Ekran kapanmasın", kind: .bool, def: true, note: ""),
            Item(key: "pwr.thermal", title: "Isınınca 480p15'e düş", kind: .bool, def: true, note: "")])
    ]
    static let defs: [String: Any] = {
        var d = [String: Any]()
        for s in sections { for i in s.items { d[i.key] = i.def } }
        return d
    }()
    static func bool(_ k: String) -> Bool { (UserDefaults.standard.object(forKey: k) as? Bool) ?? (defs[k] as? Bool ?? false) }
    static func int(_ k: String) -> Int { (UserDefaults.standard.object(forKey: k) as? Int) ?? (defs[k] as? Int ?? 0) }
    static func str(_ k: String) -> String { UserDefaults.standard.string(forKey: k) ?? (defs[k] as? String ?? "") }
    static func set(_ k: String, _ v: Any) { UserDefaults.standard.set(v, forKey: k) }
    static func reset() { for k in defs.keys { UserDefaults.standard.removeObject(forKey: k) } }
    static func display(_ i: Item) -> String {
        switch i.kind { case .int: return "\(int(i.key))"; default: return str(i.key) }
    }
}
