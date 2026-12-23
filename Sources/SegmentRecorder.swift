import AVFoundation

final class SegmentRecorder {
    private let q = DispatchQueue(label: "rec", qos: .utility)
    private let lock = NSLock()

    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var startPTS = CMTime.invalid
    private var lastPTS = CMTime.invalid
    private var dims = (0, 0)
    private var tmpURL: URL?, finalURL: URL?
    private var segLen = 60.0
    private var nextRetryAt: TimeInterval = 0

    private var _currentFile = ""
    private var _inFlight = 0
    private let maxInFlight = 2

    var currentFile: String {
        lock.lock(); defer { lock.unlock() }
        return _currentFile
    }

    func append(_ sb: CMSampleBuffer) {
        lock.lock()
        if _inFlight >= maxInFlight {
            lock.unlock()
            return
        }
        _inFlight += 1
        lock.unlock()

        q.async {
            defer {
                self.lock.lock()
                self._inFlight -= 1
                self.lock.unlock()
            }
            self.handle(sb)
        }
    }

    func restart() {
        q.async {
            self.nextRetryAt = 0
            if self.writer != nil { self.finish(at: self.lastPTS) }
        }
    }

    private func handle(_ sb: CMSampleBuffer) {
        guard let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        let pts = CMSampleBufferGetPresentationTimeStamp(sb)
        lastPTS = pts

        if let wr = writer, wr.status == .failed {
            Status.lastError = "rec writer failed: \(wr.error?.localizedDescription ?? "?")"
            Log.w(Status.lastError)
            finish(at: pts)
        }

        let needRotate: Bool
        if writer == nil || dims.0 != w || dims.1 != h {
            needRotate = true
        } else {
            let dt = CMTimeGetSeconds(pts - startPTS)
            needRotate = dt < 0 || dt >= segLen
        }

        if needRotate {
            let now = ProcessInfo.processInfo.systemUptime
            if writer == nil && now < nextRetryAt { return }
            finish(at: pts)
            begin(sb, w, h, pts)
        }

        if let i = input, i.isReadyForMoreMediaData, writer?.status == .writing {
            i.append(sb)
        }
    }

    private func begin(_ sb: CMSampleBuffer, _ w: Int, _ h: Int, _ pts: CMTime) {
        segLen = Double(max(6, Settings.int("rec.segsec")))
        let fps = max(1, Settings.int("cam.fps"))
        let fm = FileManager.default
        let stamp = DateFmt.fileStamp()
        var name = "cam_\(stamp).mp4"
        var n = 1
        while fm.fileExists(atPath: Config.recDir + "/" + name) || fm.fileExists(atPath: Config.recDir + "/tmp_" + name) {
            name = "cam_\(stamp)_\(n).mp4"
            n += 1
        }
        let final = URL(fileURLWithPath: Config.recDir + "/" + name)
        let tmp = URL(fileURLWithPath: Config.recDir + "/tmp_" + name)

        do {
            let wr = try AVAssetWriter(outputURL: tmp, fileType: .mp4)
            wr.movieFragmentInterval = CMTime(seconds: 10, preferredTimescale: 1) // crash-recoverable fragments
            let settings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: w,
                AVVideoHeightKey: h,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: max(100, Settings.int("rec.kbps")) * 1000,
                    AVVideoExpectedSourceFrameRateKey: fps,
                    AVVideoMaxKeyFrameIntervalDurationKey: Double(max(1, Settings.int("rec.keyint"))),
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                    AVVideoAllowFrameReorderingKey: false
                ]
            ]
            let inp = AVAssetWriterInput(mediaType: .video, outputSettings: settings,
                                         sourceFormatHint: CMSampleBufferGetFormatDescription(sb))
            inp.expectsMediaDataInRealTime = true
            guard wr.canAdd(inp) else {
                Status.lastError = "rec cannot add input"
                nextRetryAt = ProcessInfo.processInfo.systemUptime + 2
                return
            }
            wr.add(inp)
            guard wr.startWriting() else {
                Status.lastError = "rec startWriting: \(wr.error?.localizedDescription ?? "?")"
                Log.w(Status.lastError)
                nextRetryAt = ProcessInfo.processInfo.systemUptime + 2
                return
            }
            wr.startSession(atSourceTime: pts)
            writer = wr; input = inp; startPTS = pts; dims = (w, h)
            tmpURL = tmp; finalURL = final
            lock.lock(); _currentFile = name; lock.unlock()
            Log.w("recording -> \(name) \(w)x\(h)")
        } catch {
            Status.lastError = "rec init: \(error)"
            Log.w(Status.lastError)
            writer = nil
            nextRetryAt = ProcessInfo.processInfo.systemUptime + 2
        }
    }

    private func finish(at pts: CMTime) {
        guard let wr = writer, let tmp = tmpURL, let fin = finalURL else { writer = nil; return }
        let start = startPTS
        writer = nil; input = nil; tmpURL = nil; finalURL = nil; startPTS = .invalid; dims = (0, 0)
        lock.lock(); _currentFile = ""; lock.unlock()

        let inp = wr.inputs.first
        if wr.status == .writing {
            inp?.markAsFinished()
            if pts.isValid && start.isValid && pts >= start {
                wr.endSession(atSourceTime: pts)
            }
            wr.finishWriting {
                let fm = FileManager.default
                if wr.status == .completed {
                    try? fm.moveItem(at: tmp, to: fin)
                } else {
                    Log.w("finishWriting status=\(wr.status.rawValue) \(wr.error?.localizedDescription ?? "")")
                    let sz = (try? fm.attributesOfItem(atPath: tmp.path)[.size] as? Int64) ?? 0
                    if sz < 4096 { try? fm.removeItem(at: tmp) }
                }
            }
        } else {
            try? FileManager.default.removeItem(at: tmp)
        }
    }
}
