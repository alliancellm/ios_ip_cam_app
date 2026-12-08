import AVFoundation

final class SegmentRecorder {
    private let q = DispatchQueue(label: "rec")
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var startPTS = CMTime.invalid
    private var dims = (0, 0)
    private var tmpURL: URL?, finalURL: URL?
    private(set) var currentFile = ""
    private var segLen = 60.0, lastPTS = CMTime.zero

    func append(_ sb: CMSampleBuffer) { q.async { self.handle(sb) } }
    func restart() { q.async { if self.writer != nil { self.finish(at: self.lastPTS) } } }

    private func handle(_ sb: CMSampleBuffer) {
        guard let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        let pts = CMSampleBufferGetPresentationTimeStamp(sb)
        lastPTS = pts
        if let wr = writer, wr.status == .failed {
            Status.lastError = "rec writer failed: \(wr.error?.localizedDescription ?? "?")"
            Log.w(Status.lastError); finish(at: pts); 
        }
        if writer == nil || dims.0 != w || dims.1 != h || CMTimeGetSeconds(pts - startPTS) >= segLen {
            finish(at: pts)
            begin(sb, w, h, pts)
        }
        if let i = input, i.isReadyForMoreMediaData, writer?.status == .writing { i.append(sb) }
    }

    private func begin(_ sb: CMSampleBuffer, _ w: Int, _ h: Int, _ pts: CMTime) {
        segLen = Double(max(5, Settings.int("rec.segsec")))
        let df = DateFormatter(); df.dateFormat = "yyyyMMdd_HHmmss"
        let name = "cam_\(df.string(from: Date())).mp4"
        let final = URL(fileURLWithPath: Config.recDir + "/" + name)
        let tmp = URL(fileURLWithPath: Config.recDir + "/" + name + ".tmp")
        do {
            // DOĞRULA: .tmp uzantısıyla fileType: .mp4 açıkça verildiği için çalışması beklenir.
            let wr = try AVAssetWriter(outputURL: tmp, fileType: .mp4)
            wr.movieFragmentInterval = CMTime(seconds: 10, preferredTimescale: 1) // çökmede kurtarılabilir
            let settings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: max(100, Settings.int("rec.kbps")) * 1000,
                    AVVideoMaxKeyFrameIntervalDurationKey: Double(max(1, Settings.int("rec.keyint"))),
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                    AVVideoAllowFrameReorderingKey: false]]
            let inp = AVAssetWriterInput(mediaType: .video, outputSettings: settings,
                                         sourceFormatHint: CMSampleBufferGetFormatDescription(sb))
            inp.expectsMediaDataInRealTime = true
            guard wr.canAdd(inp) else { Status.lastError = "rec cannot add input"; return }
            wr.add(inp)
            guard wr.startWriting() else { Status.lastError = "rec startWriting: \(wr.error?.localizedDescription ?? "?")"; Log.w(Status.lastError); return }
            wr.startSession(atSourceTime: pts)
            writer = wr; input = inp; startPTS = pts; dims = (w, h)
            tmpURL = tmp; finalURL = final; currentFile = name
            Log.w("recording -> \(name) \(w)x\(h)")
        } catch { Status.lastError = "rec init: \(error)"; Log.w(Status.lastError); writer = nil }
    }

    private func finish(at pts: CMTime) {
        guard let wr = writer, let tmp = tmpURL, let fin = finalURL else { writer = nil; return }
        writer = nil; input = nil; currentFile = ""
        let inp = wr.inputs.first
        if wr.status == .writing {
            inp?.markAsFinished()
            wr.endSession(atSourceTime: pts)
            wr.finishWriting {
                if wr.status == .completed { try? FileManager.default.moveItem(at: tmp, to: fin) }
                else { Log.w("finishWriting status=\(wr.status.rawValue) \(wr.error?.localizedDescription ?? "")") }
            }
        } else { try? FileManager.default.removeItem(at: tmp) }
    }
}
