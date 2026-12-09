import AVFoundation
import UniformTypeIdentifiers

// DOĞRULA: AVAssetWriter(contentType:), outputFileTypeProfile=.mpeg4AppleHLS, preferredOutputSegmentInterval,
// AVAssetWriterDelegate segment API'si iOS 14.0+ olarak belgelenmiştir; iOS 15.8'de cihazda test et.
final class HLSWriter: NSObject, AVAssetWriterDelegate {
    private let q = DispatchQueue(label: "hls", qos: .userInitiated)
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var dims = (0, 0)
    private var segs: [(name: String, dur: Double)] = []
    private var mediaSeq = 0, discSeq = 0, counter = 0, epoch = 0
    private var initName = ""
    private var win = 6
    private(set) var lastSegmentAt = Date.distantPast
    private(set) var bytesOut = 0
    private let lock = NSLock()
    private var writeHLS = true
    private var sink: FragmentRecorder?

    func configure(writeHLS: Bool, sink: FragmentRecorder?) {
        q.async {
            self.writeHLS = writeHLS
            if self.sink !== sink { self.sink?.closeFile(); self.sink = sink }
        }
    }

    func takeBytes() -> Int { lock.lock(); defer { lock.unlock() }; let b = bytesOut; bytesOut = 0; return b }

    func append(_ sb: CMSampleBuffer) { q.async { self.handle(sb) } }
    func restart() { q.async { self.reset() } }

    private func handle(_ sb: CMSampleBuffer) {
        guard let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        let pts = CMSampleBufferGetPresentationTimeStamp(sb)
        if let wr = writer, wr.status == .failed {
            Status.lastError = "hls writer failed: \(wr.error?.localizedDescription ?? "?")"; Log.w(Status.lastError)
            writer = nil
        }
        if writer == nil || dims.0 != w || dims.1 != h { reset(); begin(sb, w, h, pts) }
        if let i = input, i.isReadyForMoreMediaData, writer?.status == .writing { i.append(sb) }
    }

    private func reset() {
        sink?.closeFile()
        if let wr = writer, wr.status == .writing { input?.markAsFinished(); wr.cancelWriting() }
        writer = nil; input = nil
        mediaSeq += segs.count; discSeq += 1
        for s in segs { try? FileManager.default.removeItem(atPath: Config.hlsDir + "/" + s.name) }
        segs = []
        if !initName.isEmpty { try? FileManager.default.removeItem(atPath: Config.hlsDir + "/" + initName) }
    }

    private func begin(_ sb: CMSampleBuffer, _ w: Int, _ h: Int, _ pts: CMTime) {
        win = max(3, Settings.int("hls.window"))
        let seg = Double(max(1, Settings.int("hls.segsec")))
        epoch += 1; initName = "init_\(epoch).mp4"
        let wr = AVAssetWriter(contentType: UTType(AVFileType.mp4.rawValue)!)
        wr.outputFileTypeProfile = .mpeg4AppleHLS
        wr.preferredOutputSegmentInterval = CMTime(seconds: seg, preferredTimescale: 1)
        wr.initialSegmentStartTime = pts
        wr.delegate = self
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: max(100, Settings.int("hls.kbps")) * 1000,
                AVVideoMaxKeyFrameIntervalDurationKey: seg, // segment sınırı keyframe'e denk gelmeli
                AVVideoProfileLevelKey: AVVideoProfileLevelH264MainAutoLevel,
                AVVideoAllowFrameReorderingKey: false]]
        let inp = AVAssetWriterInput(mediaType: .video, outputSettings: settings,
                                     sourceFormatHint: CMSampleBufferGetFormatDescription(sb))
        inp.expectsMediaDataInRealTime = true
        guard wr.canAdd(inp) else { Status.lastError = "hls cannot add input"; return }
        wr.add(inp)
        guard wr.startWriting() else { Status.lastError = "hls startWriting: \(wr.error?.localizedDescription ?? "?")"; Log.w(Status.lastError); return }
        wr.startSession(atSourceTime: pts)
        writer = wr; input = inp; dims = (w, h)
        Log.w("hls started \(w)x\(h)")
    }

    func assetWriter(_ writer: AVAssetWriter, didOutputSegmentData segmentData: Data,
                     segmentType: AVAssetSegmentType, segmentReport: AVAssetSegmentReport?) {
        q.async {
            lock_bytes: do { self.lock.lock(); self.bytesOut += segmentData.count; self.lock.unlock() }
            if segmentType == .initialization {
                self.sink?.gotInit(segmentData)
                if self.writeHLS { try? segmentData.write(to: URL(fileURLWithPath: Config.hlsDir + "/" + self.initName), options: .atomic) }
                return
            }
            let dur = segmentReport?.trackReports.first.map { CMTimeGetSeconds($0.duration) } ?? 2.0
            self.sink?.gotSegment(segmentData, dur: dur)
            guard self.writeHLS else { return }
            let name = "seg_\(self.counter).m4s"; self.counter += 1
            do { try segmentData.write(to: URL(fileURLWithPath: Config.hlsDir + "/" + name), options: .atomic) }
            catch { Status.lastError = "hls write: \(error)"; Log.w(Status.lastError); return }
            self.segs.append((name, dur))
            while self.segs.count > self.win {
                let old = self.segs.removeFirst(); self.mediaSeq += 1
                try? FileManager.default.removeItem(atPath: Config.hlsDir + "/" + old.name)
            }
            self.lastSegmentAt = Date()
            self.writePlaylist()
        }
    }

    private func writePlaylist() {
        let target = Int(ceil(segs.map { $0.dur }.max() ?? 2))
        var s = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:\(max(target, 2))\n"
        s += "#EXT-X-MEDIA-SEQUENCE:\(mediaSeq)\n#EXT-X-DISCONTINUITY-SEQUENCE:\(discSeq)\n"
        s += "#EXT-X-MAP:URI=\"\(initName)\"\n"
        for g in segs { s += String(format: "#EXTINF:%.3f,\n", g.dur) + g.name + "\n" }
        try? s.data(using: .utf8)!.write(to: URL(fileURLWithPath: Config.hlsDir + "/stream.m3u8"), options: .atomic)
    }
}
