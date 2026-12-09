import Foundation
import Network

/// Yalnızca loopback (127.0.0.1:8081) dinler; nginx /api/ isteklerini buraya yönlendirir.
/// DOĞRULA: sandbox'lı uygulamada loopback NWListener'ın çalışması.
final class ApiServer {
    var onApply: (() -> Void)?
    private var listener: NWListener?
    private let q = DispatchQueue(label: "api", qos: .utility)

    func start(port: UInt16 = 8081) {
        let p = NWParameters.tcp
        p.requiredInterfaceType = .loopback
        p.allowLocalEndpointReuse = true
        guard let prt = NWEndpoint.Port(rawValue: port), let l = try? NWListener(using: p, on: prt) else { Log.w("api: listener failed"); return }
        l.stateUpdateHandler = { Log.w("api state: \($0)") }
        l.newConnectionHandler = { [weak self] c in
            guard let s = self else { c.cancel(); return }
            c.start(queue: s.q); s.read(c, Data())
        }
        l.start(queue: q); listener = l
    }

    private func read(_ c: NWConnection, _ buf: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, err in
            guard let s = self else { c.cancel(); return }
            var b = buf; if let d = data { b.append(d) }
            if err != nil || b.count > 1_000_000 { c.cancel(); return }
            if let r = b.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: b[b.startIndex..<r.lowerBound], as: UTF8.self)
                var cl = 0
                for line in head.components(separatedBy: "\r\n") where line.lowercased().hasPrefix("content-length:") {
                    cl = Int(line.dropFirst(15).trimmingCharacters(in: .whitespaces)) ?? 0
                }
                let body = Data(b[r.upperBound...])
                if body.count >= cl { s.respond(c, head, body); return }
            }
            if done { c.cancel(); return }
            s.read(c, b)
        }
    }

    private func respond(_ c: NWConnection, _ head: String, _ body: Data) {
        let parts = (head.components(separatedBy: "\r\n").first ?? "").split(separator: " ")
        guard parts.count >= 2 else { c.cancel(); return }
        let pq = String(parts[1]).split(separator: "?", maxSplits: 1)
        var query = [String: String]()
        if pq.count > 1 {
            for kv in pq[1].split(separator: "&") {
                let x = kv.split(separator: "=", maxSplits: 1)
                if x.count == 2 { query[String(x[0])] = String(x[1]).removingPercentEncoding ?? "" }
            }
        }
        let (code, type, out) = route(String(parts[0]), String(pq.first ?? ""), query, body)
        let h = "HTTP/1.1 \(code) \(code == 200 ? "OK" : "Error")\r\nContent-Type: \(type); charset=utf-8\r\nContent-Length: \(out.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        var data = Data(h.utf8); data.append(out)
        c.send(content: data, completion: .contentProcessed { _ in c.cancel() })
    }

    private func json(_ o: Any, _ code: Int = 200) -> (Int, String, Data) {
        (code, "application/json", (try? JSONSerialization.data(withJSONObject: o)) ?? Data("{}".utf8))
    }

    private static func safe(_ n: String) -> Bool {
        !n.contains("/") && n.hasSuffix(".mp4") && !n.hasPrefix("tmp_") && !n.hasPrefix(".")
    }

    private func recordingNames() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: Config.recDir)) ?? []).filter { ApiServer.safe($0) }.sorted(by: >)
    }

    private func route(_ method: String, _ path: String, _ query: [String: String], _ body: Data) -> (Int, String, Data) {
        let fm = FileManager.default
        let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        switch (method, path) {
        case ("GET", "/api/status"):
            return (200, "application/json", fm.contents(atPath: Config.hlsDir + "/status.json") ?? Data("{}".utf8))

        case ("GET", "/api/settings"):
            let secs: [[String: Any]] = Settings.sections.map { s in
                ["title": s.title, "items": s.items.map { i -> [String: Any] in
                    var d: [String: Any] = ["key": i.key, "title": i.title, "note": i.note]
                    switch i.kind {
                    case .bool: d["type"] = "bool"; d["value"] = Settings.bool(i.key)
                    case .int: d["type"] = "int"; d["value"] = Settings.int(i.key)
                    case .text: d["type"] = "text"; d["value"] = Settings.str(i.key)
                    case .choice(let o): d["type"] = "choice"; d["choices"] = o; d["value"] = Settings.str(i.key)
                    }
                    return d
                }]
            }
            return json(secs)

        case ("POST", "/api/settings"):
            var items = [String: Item]()
            for s in Settings.sections { for i in s.items { items[i.key] = i } }
            var n = 0
            for (k, v) in obj {
                guard let it = items[k] else { continue }
                switch it.kind {
                case .bool: if let b = v as? Bool { Settings.set(k, b); n += 1 }
                case .int: if let x = v as? Int { Settings.set(k, x); n += 1 }
                case .text: if let x = v as? String { Settings.set(k, x); n += 1 }
                case .choice(let o): if let x = v as? String, o.contains(x) { Settings.set(k, x); n += 1 }
                }
            }
            return json(["saved": n])

        case ("POST", "/api/apply"):
            DispatchQueue.main.async { self.onApply?() }
            return json(["ok": true])

        case ("POST", "/api/reset"):
            Settings.reset(); return json(["ok": true])

        case ("GET", "/api/log"):
            let n = min(1000, Int(query["n"] ?? "") ?? 200)
            let d = fm.contents(atPath: Log.path) ?? Data()
            let lines = String(decoding: d.suffix(60_000), as: UTF8.self).split(separator: "\n").suffix(n)
            return (200, "text/plain", Data(lines.joined(separator: "\n").utf8))

        case ("GET", "/api/recordings"):
            let limit = min(500, Int(query["limit"] ?? "") ?? 50), off = Int(query["offset"] ?? "") ?? 0
            let names = recordingNames()
            let files: [[String: Any]] = names.dropFirst(off).prefix(limit).map { n in
                let a = try? fm.attributesOfItem(atPath: Config.recDir + "/" + n)
                return ["name": n, "size": (a?[.size] as? Int64) ?? 0,
                        "mtime": Int(((a?[.modificationDate] as? Date) ?? Date()).timeIntervalSince1970)]
            }
            return json(["total": names.count, "files": files])

        case ("POST", "/api/recordings/delete"):
            var n = 0
            if let names = obj["names"] as? [String] {
                for x in names where ApiServer.safe(x) { if (try? fm.removeItem(atPath: Config.recDir + "/" + x)) != nil { n += 1 } }
            }
            if let d = obj["olderThanDays"] as? Int, d >= 0 {
                let cut = StorageManager.cutoffName(days: d)
                for x in recordingNames() where x < cut { if (try? fm.removeItem(atPath: Config.recDir + "/" + x)) != nil { n += 1 } }
            }
            return json(["deleted": n])

        default:
            return json(["error": "not found"], 404)
        }
    }
}
