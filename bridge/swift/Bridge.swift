// omxcode's Swift bridge (goal 83): Apple's Swift-only frameworks for Mojo apps. Built on a Mac by scripts/build.sh
// (scripts/swift_bridge.sh) into libomxswift.dylib, which mojoui.swiftbridge opens at run time (dlopen): an app that
// never asks for Swift links nothing new, and Linux has no dylib at all (every call there says "macOS only").
//
// The C face (every function here is @_cdecl):
//   * arguments and results are Int only: numbers, addresses, lengths. A string goes in as (address, byte length) of
//     UTF-8 the caller keeps alive for the call; Swift copies what it needs before returning. Never a struct by value.
//   * text comes back by copying into a buffer the CALLER owns (address, capacity): the function returns the bytes it
//     needs, and copies only when they fit (otherwise the caller grows its buffer and asks again). Swift never hands
//     Mojo memory to free, and Mojo never hands Swift memory to keep.
//   * async work is a stream: a call returns a handle (an Int > 0, a key in `streams`, never an address), a Swift Task
//     does the work and queues events (PART / SNAP / FINAL / ERROR, then END); omx_next pops them, on the UI thread.
//     Each queued event wakes the AppKit host the way a finished background job does (the app delegate's jobsEnded:
//     on the main queue → App.jobs_message() → update()), at most one wake waiting at a time. No blocking anywhere.
//   * omx_free(handle) ends a stream (cancelling its Task) and drops what it still holds; omx_live() and
//     omx_pending_bytes() count what is left, so a test proves nothing leaks.

import Foundation
import AppKit

// event kinds (mojoui.swiftbridge has the same numbers)
let EV_NONE = 0      // nothing yet
let EV_PART = 1      // more text: append it
let EV_FINAL = 2     // the finished text (whole)
let EV_ERROR = 3     // why it stopped, in words
let EV_END = 4       // the stream is finished and drained: free it
let EV_SNAP = 5      // the text so far (whole): replace what you had
let EV_TOO_SMALL = -2  // the next event's text needs more room than given: *len_out says how much
let EV_UNKNOWN = -1    // no such stream

final class OmxStream {
    let lock = NSLock()
    var events: [(Int, [UInt8])] = []
    var task: Task<Void, Never>? = nil
    var ended = false       // the Task finished: END follows the last event
    var cancelled = false
    var state: AnyObject? = nil   // a module's own state (a speech session's input, …)
    var onCancel: (() -> Void)? = nil

    func push(_ kind: Int, _ text: String) {
        lock.lock()
        if !cancelled { events.append((kind, Array(text.utf8))) }
        lock.unlock()
        omxWake()
    }

    func finish() {
        lock.lock(); ended = true; lock.unlock()
        omxWake()
    }

    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
}

let registryLock = NSLock()
var streams: [Int: OmxStream] = [:]
var nextHandle = 1

func omxRegister(_ s: OmxStream) -> Int {
    registryLock.lock(); defer { registryLock.unlock() }
    let h = nextHandle
    nextHandle += 1
    streams[h] = s
    return h
}

func omxStream(_ h: Int) -> OmxStream? {
    registryLock.lock(); defer { registryLock.unlock() }
    return streams[h]
}

/// A stream whose work is `body`, run in a Task; the handle is returned at once.
func omxStart(_ body: @escaping (OmxStream) async -> Void) -> Int {
    let s = OmxStream()
    let h = omxRegister(s)
    s.task = Task.detached {
        await body(s)
        s.finish()
    }
    return h
}

// ---- strings across the line

func omxString(_ ptr: Int, _ len: Int) -> String {
    guard ptr != 0, len > 0, let p = UnsafeRawPointer(bitPattern: ptr) else { return "" }
    return String(decoding: UnsafeRawBufferPointer(start: p, count: len), as: UTF8.self)
}

/// Copies `bytes` to the caller's buffer when they fit; returns how many bytes they are either way.
func omxCopyOut(_ bytes: [UInt8], _ out: Int, _ cap: Int) -> Int {
    if bytes.count <= cap, out != 0, let p = UnsafeMutableRawPointer(bitPattern: out) {
        bytes.withUnsafeBytes { src in
            if let base = src.baseAddress { p.copyMemory(from: base, byteCount: bytes.count) }
        }
    }
    return bytes.count
}

// ---- waking the host

var wakeOn = true
var wakePending = false
let wakeLock = NSLock()
var wakesSent = 0

/// The AppKit host's jobsEnded: on the main queue (mojoui.wake.UIWaker's path), one at a time; nothing without an app
/// (a test program: it polls).
func omxWake() {
    wakeLock.lock()
    if !wakeOn || wakePending { wakeLock.unlock(); return }
    wakePending = true
    wakesSent += 1
    wakeLock.unlock()
    DispatchQueue.main.async {
        wakeLock.lock(); wakePending = false; wakeLock.unlock()
        let sel = NSSelectorFromString("jobsEnded:")
        if let d = NSApp?.delegate as? NSObject, d.responds(to: sel) {
            _ = d.perform(sel, with: nil)
        }
    }
}

// ---- the C face

@_cdecl("omx_bridge_version")
public func omx_bridge_version() -> Int { return 1 }

@_cdecl("omx_os_version")
public func omx_os_version() -> Int {
    let v = ProcessInfo.processInfo.operatingSystemVersion
    return v.majorVersion * 10000 + v.minorVersion * 100 + v.patchVersion
}

@_cdecl("omx_hello")
public func omx_hello(_ name: Int, _ nameLen: Int, _ out: Int, _ cap: Int) -> Int {
    let v = ProcessInfo.processInfo.operatingSystemVersion
    #if compiler(>=6.4)
    let swift = "6.4"
    #elseif compiler(>=6.0)
    let swift = "6"
    #else
    let swift = "5"
    #endif
    let text = "Hello, \(omxString(name, nameLen)), from Swift \(swift) on macOS \(v.majorVersion).\(v.minorVersion)"
    return omxCopyOut(Array(text.utf8), out, cap)
}

/// An async demo: `count` parts ("tick 1" … ), one every `everyMs` in a Task, then FINAL "done: <count> ticks".
@_cdecl("omx_demo_ticks")
public func omx_demo_ticks(_ count: Int, _ everyMs: Int) -> Int {
    return omxStart { s in
        for k in 1...max(count, 1) {
            if Task.isCancelled || s.isCancelled { return }
            try? await Task.sleep(nanoseconds: UInt64(max(everyMs, 0)) * 1_000_000)
            if Task.isCancelled || s.isCancelled { return }
            s.push(EV_PART, k == 1 ? "tick 1" : " tick \(k)")
        }
        s.push(EV_FINAL, "done: \(count) ticks")
    }
}

/// The next event of stream `h`: its kind (EV_*), its text copied to (out, cap) and its length written at lenOut.
/// EV_TOO_SMALL: nothing popped, *lenOut is the room needed. EV_END once finished and drained.
@_cdecl("omx_next")
public func omx_next(_ h: Int, _ out: Int, _ cap: Int, _ lenOut: Int) -> Int {
    guard let s = omxStream(h) else { return EV_UNKNOWN }
    let len = UnsafeMutablePointer<Int>(bitPattern: lenOut)
    s.lock.lock(); defer { s.lock.unlock() }
    if s.events.isEmpty {
        len?.pointee = 0
        return s.ended ? EV_END : EV_NONE
    }
    let (kind, bytes) = s.events[0]
    len?.pointee = bytes.count
    if bytes.count > cap { return EV_TOO_SMALL }
    _ = omxCopyOut(bytes, out, cap)
    s.events.removeFirst()
    return kind
}

@_cdecl("omx_cancel")
public func omx_cancel(_ h: Int) -> Int {
    guard let s = omxStream(h) else { return -1 }
    s.lock.lock()
    let first = !s.cancelled
    s.cancelled = true
    s.events.removeAll()
    let hook = s.onCancel
    s.lock.unlock()
    s.task?.cancel()
    if first { hook?() }
    return 0
}

@_cdecl("omx_free")
public func omx_free(_ h: Int) -> Int {
    if omx_cancel(h) != 0 { return -1 }
    registryLock.lock()
    let s = streams.removeValue(forKey: h)
    registryLock.unlock()
    s?.lock.lock(); s?.state = nil; s?.onCancel = nil; s?.lock.unlock()
    return 0
}

@_cdecl("omx_live")
public func omx_live() -> Int {
    registryLock.lock(); defer { registryLock.unlock() }
    return streams.count
}

@_cdecl("omx_pending_bytes")
public func omx_pending_bytes() -> Int {
    registryLock.lock()
    let all = Array(streams.values)
    registryLock.unlock()
    var n = 0
    for s in all { s.lock.lock(); for e in s.events { n += e.1.count }; s.lock.unlock() }
    return n
}

@_cdecl("omx_set_wake")
public func omx_set_wake(_ on: Int) -> Int {
    wakeLock.lock(); defer { wakeLock.unlock() }
    wakeOn = on != 0
    return wakesSent
}

/// An async echo for tests: one FINAL holding `text` repeated `times` times (a big event: the caller's buffer grows).
@_cdecl("omx_demo_echo")
public func omx_demo_echo(_ text: Int, _ len: Int, _ times: Int) -> Int {
    let t = omxString(text, len)  // (copied now: the caller's string may be gone when the Task runs)
    return omxStart { s in
        s.push(EV_FINAL, String(repeating: t, count: max(times, 0)))
    }
}

/// Runs the main thread's run loop for `ms` milliseconds (call it on the main thread): what an app's run loop does
/// between events. For a program with no app (a test): frameworks that finish their work on the main queue need it.
@_cdecl("omx_pump")
public func omx_pump(_ ms: Int) -> Int {
    guard Thread.isMainThread else { return -1 }
    if NSApp != nil { return -2 }  // (inside an app: never a nested run loop, it would re-enter update() through jobsEnded:)
    _ = CFRunLoopRunInMode(CFRunLoopMode.defaultMode, Double(max(ms, 0)) / 1000.0, false)
    return 0
}
