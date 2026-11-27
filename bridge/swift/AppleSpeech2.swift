// Apple's new on-device speech analyser (SpeechAnalyzer + SpeechTranscriber, macOS 26+) for mojoui.applespeech2
// (goal 83 M3). Nothing leaves the Mac. Audio comes either from Mojo (16 kHz mono float samples fed with
// omx_speech2_feed: the dictation engine's microphone, or a recording) or from the microphone captured here
// (AVAudioEngine; flag 2) for an app with no microphone of its own.
//   omx_speech2_status() -> 0 available, 1 not on this Mac, 4 macOS older than 26
//   omx_speech2_begin(locale, flags) -> stream handle. flags: 1 may download the language's model, 2 capture the
//       microphone here, 4 fast results (earlier, rougher partials)
//   omx_speech2_feed(h, samples address, count) -> 0 (copied before it returns); -1 unknown handle
//   omx_speech2_end(h): no more audio; the last words are finalised, FINAL follows, then END
// Events: SNAP = every word so far (finalised + still changing), FINAL = the finished text, ERROR = why, in words.

import Foundation
import AVFoundation
#if canImport(Speech)
import Speech
#endif

let SP_DOWNLOAD = 1
let SP_MIC = 2
let SP_FAST = 4

final class Speech2Input {
    let lock = NSLock()
    var pending: [AVAudioPCMBuffer] = []   // fed before the analyser's format is known
    var target: AVAudioFormat? = nil
    var converter: AVAudioConverter? = nil
    var ended = false
    var yield: ((AVAudioPCMBuffer) -> Void)? = nil
    var finish: (() -> Void)? = nil
    var engine: AVAudioEngine? = nil
    let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!

    /// A buffer in `from`'s format as the analyser's format (nil when it can't be converted).
    func convert(_ buf: AVAudioPCMBuffer, _ conv: AVAudioConverter, _ to: AVAudioFormat) -> AVAudioPCMBuffer? {
        if buf.format == to { return buf }
        let cap = AVAudioFrameCount(Double(buf.frameLength) * to.sampleRate / buf.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: cap) else { return nil }
        var given = false
        var err: NSError? = nil
        conv.convert(to: out, error: &err) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return buf
        }
        return err == nil ? out : nil
    }

    func push(_ buf: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        if ended { return }
        guard let to = target, let conv = converter, let y = yield else { pending.append(buf); return }
        if let b = convert(buf, conv, to) { y(b) }
    }

    /// The analyser's format is known: what waited goes now (and the end, if it came first).
    func ready(_ to: AVAudioFormat, _ y: @escaping (AVAudioPCMBuffer) -> Void, _ f: @escaping () -> Void) {
        lock.lock(); defer { lock.unlock() }
        target = to
        converter = AVAudioConverter(from: source, to: to)
        yield = y
        finish = f
        for b in pending { if let c = converter, let out = convert(b, c, to) { y(out) } }
        pending.removeAll()
        if ended { f() }
    }

    func end() {
        lock.lock()
        let first = !ended
        ended = true
        let f = finish
        let e = engine
        engine = nil
        lock.unlock()
        if let e = e { e.inputNode.removeTap(onBus: 0); e.stop() }
        if first { f?() }
    }
}

@_cdecl("omx_speech2_status")
public func omx_speech2_status() -> Int {
    #if canImport(Speech)
    if #available(macOS 26.0, *) {
        return SpeechTranscriber.isAvailable ? 0 : 1
    }
    #endif
    return 4
}

@_cdecl("omx_speech2_begin")
public func omx_speech2_begin(_ loc: Int, _ locLen: Int, _ flags: Int) -> Int {
    let locale = omxString(loc, locLen)
    let input = Speech2Input()
    let h = omxStart { s in
        #if canImport(Speech)
        if #available(macOS 26.0, *) {
            await speech2Run(s, input, locale, flags)
            return
        }
        #endif
        s.push(EV_ERROR, "Apple's speech analyser needs macOS 26 or later")
    }
    if let s = omxStream(h) {
        s.lock.lock(); s.state = input; s.onCancel = { input.end() }; s.lock.unlock()
    }
    return h
}

@_cdecl("omx_speech2_feed")
public func omx_speech2_feed(_ h: Int, _ samples: Int, _ count: Int) -> Int {
    guard let s = omxStream(h) else { return -1 }
    s.lock.lock(); let input = s.state as? Speech2Input; s.lock.unlock()
    guard let inp = input, count > 0, let src = UnsafePointer<Float>(bitPattern: samples),
          let buf = AVAudioPCMBuffer(pcmFormat: inp.source, frameCapacity: AVAudioFrameCount(count)) else { return 0 }
    buf.floatChannelData![0].update(from: src, count: count)  // (copied: Mojo's list may go after the call)
    buf.frameLength = AVAudioFrameCount(count)
    inp.push(buf)
    return 0
}

@_cdecl("omx_speech2_end")
public func omx_speech2_end(_ h: Int) -> Int {
    guard let s = omxStream(h) else { return -1 }
    s.lock.lock(); let input = s.state as? Speech2Input; s.lock.unlock()
    input?.end()
    return 0
}

#if canImport(Speech)
@available(macOS 26.0, *)
func speech2Run(_ s: OmxStream, _ input: Speech2Input, _ localeName: String, _ flags: Int) async {
    guard SpeechTranscriber.isAvailable else {
        s.push(EV_ERROR, "Apple's speech analyser isn't available on this Mac")
        return
    }
    let want = localeName.isEmpty ? Locale.current : Locale(identifier: localeName)
    guard let loc = await SpeechTranscriber.supportedLocale(equivalentTo: want) else {
        s.push(EV_ERROR, "Apple's speech analyser has no model for \(want.identifier)")
        return
    }
    var reporting: Set<SpeechTranscriber.ReportingOption> = [.volatileResults]
    if flags & SP_FAST != 0 { reporting.insert(.fastResults) }
    let transcriber = SpeechTranscriber(locale: loc, transcriptionOptions: [], reportingOptions: reporting, attributeOptions: [])
    let installed = await SpeechTranscriber.installedLocales.contains { $0.identifier(.bcp47) == loc.identifier(.bcp47) }
    if !installed {
        if flags & SP_DOWNLOAD == 0 {
            s.push(EV_ERROR, "the speech model for \(loc.identifier) isn't on this Mac yet (the app may download it once you say yes)")
            return
        }
        do {
            if let req = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await req.downloadAndInstall()
            }
        } catch {
            s.push(EV_ERROR, "the speech model for \(loc.identifier) didn't download: \(error.localizedDescription)")
            return
        }
    }
    let analyzer = SpeechAnalyzer(modules: [transcriber])
    guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
        s.push(EV_ERROR, "Apple's speech analyser offers no audio format")
        return
    }
    let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream()
    if flags & SP_MIC != 0, let why = await speech2Mic(input, format, cont) {
        s.push(EV_ERROR, why)
        return
    }
    input.ready(format, { cont.yield(AnalyzerInput(buffer: $0)) }, { cont.finish() })

    var finalized = ""
    var volatile = ""
    func join(_ a: String, _ b: String) -> String {
        if a.isEmpty { return b.trimmingCharacters(in: .whitespaces) }
        if b.isEmpty { return a }
        return b.first!.isWhitespace ? a + b : a + " " + b
    }
    let results = Task {
        do {
            for try await r in transcriber.results {
                let text = String(r.text.characters)
                if r.isFinal { finalized = join(finalized, text); volatile = "" } else { volatile = text }
                if !s.isCancelled { s.push(EV_SNAP, join(finalized, volatile)) }
            }
        } catch {
            if !s.isCancelled { s.push(EV_ERROR, "Apple's speech analyser stopped: \(error.localizedDescription)") }
        }
    }
    do {
        if let last = try await analyzer.analyzeSequence(stream) {
            try await analyzer.finalizeAndFinish(through: last)
        } else {
            await analyzer.cancelAndFinishNow()
        }
    } catch {
        if !s.isCancelled { s.push(EV_ERROR, "Apple's speech analyser stopped: \(error.localizedDescription)") }
        await analyzer.cancelAndFinishNow()
    }
    _ = await results.value
    if !s.isCancelled { s.push(EV_FINAL, join(finalized, volatile)) }
}

/// The microphone captured here (AVAudioEngine), converted to the analyser's format; nil when it runs, else why not.
@available(macOS 26.0, *)
func speech2Mic(_ input: Speech2Input, _ format: AVAudioFormat, _ cont: AsyncStream<AnalyzerInput>.Continuation) async -> String? {
    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .authorized: break
    case .notDetermined:
        if !(await AVCaptureDevice.requestAccess(for: .audio)) {
            return "the microphone isn't allowed (System Settings → Privacy & Security → Microphone)"
        }
    default:
        return "the microphone isn't allowed (System Settings → Privacy & Security → Microphone)"
    }
    let engine = AVAudioEngine()
    let node = engine.inputNode
    let native = node.outputFormat(forBus: 0)
    guard native.sampleRate > 0, let conv = AVAudioConverter(from: native, to: format) else {
        return "no microphone to listen to"
    }
    node.installTap(onBus: 0, bufferSize: 4096, format: native) { buf, _ in
        if let out = input.convert(buf, conv, format) { cont.yield(AnalyzerInput(buffer: out)) }
    }
    do {
        engine.prepare()
        try engine.start()
    } catch {
        node.removeTap(onBus: 0)
        return "the microphone didn't start: \(error.localizedDescription)"
    }
    // (the session may have been ended or freed while the permission prompt or the start ran: then stop it here, or the
    // microphone would stay open with nothing to stop it)
    let lateEnd: Bool = input.lock.withLock {
        if input.ended { return true }
        input.engine = engine
        return false
    }
    if lateEnd {
        node.removeTap(onBus: 0)
        engine.stop()
        return "the session ended before the microphone started"
    }
    return nil
}
#endif
