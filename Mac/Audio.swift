// Sound for the phone: captures what the editors play (Resolve, Premiere Pro, After Effects)
// and keeps the last two seconds as 48 kHz stereo 16-bit PCM for the phone to fetch.
import CoreMedia
import Foundation
import ScreenCaptureKit

final class AudioStore: @unchecked Sendable {
    static let rate = 48_000
    private let lock = NSLock()
    private var buffer = Data()
    private var start = 0          // byte position of buffer[0] since Displayit started
    private var lastClient = Date.distantPast
    private let keep = 48_000 * 4 * 2   // two seconds

    private var audibleAt = Date.distantPast
    var audible: Bool { lock.lock(); defer { lock.unlock() }; return Date().timeIntervalSince(audibleAt) < 1.5 }
    func reset() {
        lock.lock(); defer { lock.unlock() }
        start += buffer.count
        buffer = Data()
        audibleAt = .distantPast
    }
    func append(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        if data.withUnsafeBytes({ $0.bindMemory(to: Int16.self).contains { $0 > 16 || $0 < -16 } }) { audibleAt = Date() }
        buffer.append(data)
        if buffer.count > keep * 2 {
            let drop = buffer.count - keep
            buffer.removeSubrange(0..<drop)
            start += drop
        }
    }

    /// Everything after `from`. A new listener (or one that fell behind) starts 60 ms back from now.
    func read(from: Int) -> (Data, Int) {
        lock.lock(); defer { lock.unlock() }
        lastClient = Date()
        let end = start + buffer.count
        var f = from
        if f <= 0 || f > end || f < start { f = max(start, end - 60 * 48 * 4) }
        f -= f % 4
        return (buffer.subdata(in: (f - start)..<buffer.count), end)
    }

    /// The phone asked for sound recently.
    var wanted: Bool { lock.lock(); defer { lock.unlock() }; return Date().timeIntervalSince(lastClient) < 6 }
}
let audioStore = AudioStore()

final class AudioCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private var stream: SCStream?
    private var apps: Set<String> = []
    private let queue = DispatchQueue(label: "audio")

    @MainActor private var allAudio = false
    @MainActor private var busy = false
    @MainActor private var generation = 0
    @MainActor private var issue = ""
    @MainActor var statusText: String {
        if !audioStore.wanted { return "Tap Sound on your phone to listen." }
        if !issue.isEmpty { return issue }
        if stream == nil { return "Starting audio…" }
        if audioStore.audible { return allAudio ? "Audio detected · All Mac audio" : "Audio detected · Editors only" }
        return allAudio ? "No Mac sound detected. Play a clip." : "No editor sound. Play a clip or try All Mac audio."
    }

    @MainActor func changeSource(_ value: Bool) async {
        generation += 1
        allAudio = value
        issue = ""
        await stop()
        await update()
    }

    @MainActor func update() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        guard audioStore.wanted else { await stop(); return }
        let ticket = generation
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            guard ticket == generation, let display = content.displays.first(where:{ $0.displayID == CGMainDisplayID() }) ?? content.displays.first else { return }
            let editors = content.applications.filter { isEditor($0.bundleIdentifier) }
            let ids = allAudio ? ["*"] as Set<String> : Set(editors.map { "\($0.bundleIdentifier)-\($0.processID)" })
            if stream != nil, ids == apps { return }
            await stop()
            guard ticket == generation else { return }
            guard allAudio || !editors.isEmpty else { issue = "No editor open. Choose All Mac audio for other apps."; return }
            let config = SCStreamConfiguration()
            config.capturesAudio = true
            config.sampleRate = AudioStore.rate
            config.channelCount = 2
            config.excludesCurrentProcessAudio = true
            config.width = 64
            config.height = 64
            config.minimumFrameInterval = CMTime(value:1,timescale:1)
            let filter = allAudio ? SCContentFilter(display:display, excludingWindows:[]) :
                SCContentFilter(display:display, including:editors, exceptingWindows:[])
            let s = SCStream(filter:filter,configuration:config,delegate:self)
            try s.addStreamOutput(self, type:.audio, sampleHandlerQueue:queue)
            try s.addStreamOutput(self, type:.screen, sampleHandlerQueue:queue)
            try await s.startCapture()
            guard ticket == generation else { try? await s.stopCapture(); return }
            stream = s
            queue.sync { currentStream = s }
            apps = ids
            issue = ""
        } catch { issue = "Audio unavailable. Check Screen & System Audio Recording." }
    }
    private weak var currentStream: SCStream?
    @MainActor func stop() async {
        queue.sync { currentStream = nil }
        audioStore.reset()
        guard let s = stream else { return }
        stream = nil
        apps = []
        try? await s.stopCapture()
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in
            guard self.stream === stream else { return }
            self.stream = nil; self.apps = []
            self.issue = "Audio stopped. Reconnecting…"
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, stream === currentStream, buffer.isValid,
              let format = CMSampleBufferGetFormatDescription(buffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0, asbd.mBitsPerChannel == 32 else { return }
        let frames = CMSampleBufferGetNumSamples(buffer)
        let interleaved = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
        let channels = Int(asbd.mChannelsPerFrame)
        guard frames > 0, channels > 0 else { return }
        var out = Data(count: frames * 4)
        try? buffer.withAudioBufferList { list, _ in
            guard !list.isEmpty else { return }
            out.withUnsafeMutableBytes { raw in
                let o = raw.bindMemory(to: Int16.self)
                for ch in 0..<2 {
                    let src: UnsafePointer<Float>?
                    let stride: Int
                    if interleaved {
                        src = list.first?.mData.map { UnsafePointer($0.assumingMemoryBound(to: Float.self)) }
                        stride = channels
                    } else {
                        src = list[min(ch, list.count - 1)].mData.map { UnsafePointer($0.assumingMemoryBound(to: Float.self)) }
                        stride = 1
                    }
                    guard let src else { continue }
                    let offset = interleaved ? min(ch, channels - 1) : 0
                    for i in 0..<frames {
                        let v = max(-1, min(1, src[i * stride + offset]))
                        o[i * 2 + ch] = Int16(v * 32767)
                    }
                }
            }
        }
        audioStore.append(out)
    }
}
let audioCapture = AudioCapture()
