import Foundation
import Network

/// Yalnızca loopback (127.0.0.1:8081) dinler; nginx /api/ isteklerini buraya yönlendirir.
final class ApiServer {
    var onApply: (() -> Void)?
    private var listener: NWListener?
    private let q = DispatchQueue(label: "api", qos: .utility)
    private var port: UInt16 = 8081
    private var restartPending = false
    private var activeConnections = 0
    private let maxConnections = 32
    private let maxBodyBytes = 65_536

    func start(port: UInt16 = 8081) {
        self.port = port
        q.async { self.listen() }
    }

    private func listen() {
        listener?.cancel(); listener = nil
        let p = NWParameters.tcp
        p.requiredInterfaceType = .loopback
        p.allowLocalEndpointReuse = true
        guard let prt = NWEndpoint.Port(rawValue: port), let l = try? NWListener(using: p, on: prt) else {
            Log.w("api: listener init failed")
            scheduleRestart()
            return
        }
        l.stateUpdateHandler = { [weak self] st in
            Log.w("api state: \(st)")
            if case .failed = st { self?.scheduleRestart() }
        }
        l.newConnectionHandler = { [weak self] c in
            guard let s = self else { c.cancel(); return }
            guard s.activeConnections < s.maxConnections else { c.cancel(); return }
            s.activeConnections += 1
            var closed = false
            let finish: () -> Void = {
                guard !closed else { return }
                closed = true
                s.activeConnections = max(0, s.activeConnections - 1)
                c.cancel()
            }
            let timeout = DispatchWorkItem { finish() }
            s.q.asyncAfter(deadline: .now() + 10, execute: timeout)
            c.start(queue: s.q)
            s.read(c, Data(), timeout, finish)
        }
        l.start(queue: q)
        listener = l
    }

    private func scheduleRestart() {
        q.async {
            guard !self.restartPending else { return }
            self.restartPending = true
            self.listener?.cancel(); self.listener = nil
            self.q.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let s = self else { return }
                s.restartPending = false
                s.listen()
            }
        }
    }

    private func read(_ c: NWConnection, _ buf: Data, _ timeout: DispatchWorkItem, _ finish: @escaping () -> Void) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, err in
            guard let s = self else { timeout.cancel(); finish(); return }
            var b = buf
            if let d = data { b.append(d) }
            if err != nil || b.count > s.maxBodyBytes + 8192 { timeout.cancel(); finish(); return }
            if let r = b.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: b[b.startIndex..<r.lowerBound], as: UTF8.self)
                var cl = 0
                for line in head.components(separatedBy: "\r\n") where line.lowercased().hasPrefix("content-length:") {
                    cl = max(0, Int(line.dropFirst(15).trimmingCharacters(in: .whitespaces)) ?? 0)
                }
                if cl > s.maxBodyBytes { timeout.cancel(); finish(); return }
                let body = Data(b[r.upperBound...])
                if body.count >= cl {
                    let exact = cl > 0 ? Data(body.prefix(cl)) : Data()
                    s.respond(c, head, exact, timeout, finish)
                    return
                }
            }
            if done { timeout.cancel(); finish(); return }
            s.read(c, b, timeout, finish)
        }
    }

    private func respond(_ c: NWConnection, _ head: String, _ body: Data, _ timeout: DispatchWorkItem, _ finish: @escaping () -> Void) {
        let headerLines = head.components(separatedBy: "\r\n")
        let parts = (headerLines.first ?? "").split(separator: " ")
        guard parts.count >= 2 else { timeout.cancel(); finish(); return }
        let method = String(parts[0])
        let pq = String(parts[1]).split(separator: "?", maxSplits: 1)
        var query = [String: String]()
        if pq.count > 1 {
            for kv in pq[1].split(separator: "&") {
                let x = kv.split(separator: "=", maxSplits: 1)
                if x.count == 2 {
                    query[String(x[0])] = String(x[1]).removingPercentEncoding ?? ""
                }
            }
        }
        // CSRF mitigation: require application/json Content-Type on state-changing POST requests
        let contentType = headerLines.dropFirst().first { $0.lowercased().hasPrefix("content-type:") }?.lowercased() ?? ""
        let (code, type, out): (Int, String, Data)
        if method == "POST" && !contentType.contains("application/json") {
            (code, type, out) = json(["error": "unsupported media type"], 415)
        } else {
            (code, type, out) = route(method, String(pq.first ?? ""), query, body)
        }
        let statusText: String
        switch code {
        case 200: statusText = "OK"
        case 400: statusText = "Bad Request"
        case 404: statusText = "Not Found"
        case 415: statusText = "Unsupported Media Type"
        default: statusText = "Error"
        }
        let h = "HTTP/1.1 \(code) \(statusText)\r\nContent-Type: \(type); charset=utf-8\r\nContent-Length: \(out.count)\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n"
        var data = Data(h.utf8)
        data.append(out)
        c.send(content: data, completion: .contentProcessed { _ in
            timeout.cancel()
            finish()
        })
    }

    private func json(_ o: Any, _ code: Int = 200) -> (Int, String, Data) {
        (code, "application/json", (try? JSONSerialization.data(withJSONObject: o)) ?? Data("{}".utf8))
    }

    private static func safe(_ n: String) -> Bool {
        !n.isEmpty && n.count <= 128 && !n.contains("\0")
            && !n.contains("/") && !n.contains("\\") && !n.contains("..")
            && n.hasSuffix(".mp4") && !n.hasPrefix("tmp_") && !n.hasPrefix(".")
    }

    private func recordingNames() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: Config.recDir)) ?? [])
            .filter { ApiServer.safe($0) }
            .sorted(by: >)
    }

    private func route(_ method: String, _ path: String, _ query: [String: String], _ body: Data) -> (Int, String, Data) {
        let fm = FileManager.default
        let obj: [String: Any] = body.isEmpty ? [:] : ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:])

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
            var n = 0
            for (k, v) in obj {
                if Settings.setValidated(k, v) { n += 1 }
            }
            return json(["saved": n])

        case ("POST", "/api/apply"):
            DispatchQueue.main.async { self.onApply?() }
            return json(["ok": true])

        case ("POST", "/api/reset"):
            Settings.reset()
            return json(["ok": true])

        case ("GET", "/api/log"):
            let n = max(1, min(1000, Int(query["n"] ?? "") ?? 200))
            let d = fm.contents(atPath: Log.path) ?? Data()
            let slice: Data
            if d.count > 60_000 {
                let tail = d.suffix(60_000)
                if let nl = tail.firstIndex(of: 0x0A) {
                    slice = Data(tail[tail.index(after: nl)...])
                } else {
                    slice = Data(tail)
                }
            } else {
                slice = d
            }
            let lines = String(decoding: slice, as: UTF8.self).split(separator: "\n").suffix(n)
            return (200, "text/plain", Data(lines.joined(separator: "\n").utf8))

        case ("GET", "/api/recordings"):
            let limit = max(1, min(500, Int(query["limit"] ?? "") ?? 50))
            let off = max(0, Int(query["offset"] ?? "") ?? 0)
            let names = recordingNames()
            let files: [[String: Any]] = names.dropFirst(off).prefix(limit).map { n in
                let a = try? fm.attributesOfItem(atPath: Config.recDir + "/" + n)
                return ["name": n,
                        "size": (a?[.size] as? Int64) ?? 0,
                        "mtime": Int(((a?[.modificationDate] as? Date) ?? Date()).timeIntervalSince1970)]
            }
            return json(["total": names.count, "files": files])

        case ("POST", "/api/recordings/delete"):
            var n = 0
            if let names = obj["names"] as? [String] {
                for x in names where ApiServer.safe(x) {
                    if (try? fm.removeItem(atPath: Config.recDir + "/" + x)) != nil { n += 1 }
                }
            }
            if let d = obj["olderThanDays"] as? Int, d >= 0 {
                let cut = StorageManager.cutoffName(days: d)
                for x in recordingNames() where x < cut {
                    if (try? fm.removeItem(atPath: Config.recDir + "/" + x)) != nil { n += 1 }
                }
            }
            return json(["deleted": n])

        default:
            return json(["error": "not found"], 404)
        }
    }
}
