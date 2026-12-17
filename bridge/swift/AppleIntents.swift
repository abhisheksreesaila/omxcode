// App Intents for omxcode apps (goal 83 M4): the generic half. An app's own intents (examples/<app>/Intents.swift, listed
// in examples/<app>/swift; App Intents' titles and phrases are compile-time constants, so they live in Swift) call
// omxIntentAsk(kind, text): the request waits in this inbox, the AppKit host is woken (jobsEnded: → App.jobs_message),
// Mojo's update() takes it (omx_intent_next) and answers (omx_intent_reply), and perform() returns that answer to
// Shortcuts, Spotlight or Siri. An app that hasn't said it listens (omx_intents_listen) answers at once that it isn't
// ready; an answer that doesn't come in 10 s is a timeout, never a hang.
//   omx_intents_listen(on) -> 0
//   omx_intent_next(out, cap, idOut) -> bytes of "kind\ntext" (copied when they fit), -1 none waiting
//   omx_intent_reply(id, text) -> 0, -1 unknown id (already answered or timed out)
//   omx_intent_run(kind, text) -> stream: the app's own intent struct performed in-process (as the system would), its
//       answer as FINAL — a check that the whole path works without Shortcuts (omxIntentRunners, filled by the app's file)
import Foundation

final class IntentInbox {
    let lock = NSLock()
    var listening = false
    var nextId = 1
    var pending: [(Int, String)] = []
    var waiting: [Int: CheckedContinuation<String, Never>] = [:]
}
let intentInbox = IntentInbox()

/// For an app's intents: ask the Mojo app (kind: a word the app's update() knows, text: the intent's parameter).
public func omxIntentAsk(_ kind: String, _ text: String, timeout: Double = 10) async -> String {
    let id: Int? = intentInbox.lock.withLock {
        if !intentInbox.listening { return nil }
        let n = intentInbox.nextId
        intentInbox.nextId += 1
        return n
    }
    guard let id = id else { return "The app isn't ready for that yet." }
    return await withCheckedContinuation { (c: CheckedContinuation<String, Never>) in
        intentInbox.lock.withLock {
            intentInbox.waiting[id] = c
            intentInbox.pending.append((id, kind + "\n" + text))
        }
        omxWake()
        Task.detached {
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1e9))
            let late: CheckedContinuation<String, Never>? = intentInbox.lock.withLock {
                intentInbox.pending.removeAll { $0.0 == id }
                return intentInbox.waiting.removeValue(forKey: id)
            }
            late?.resume(returning: "The app didn't answer in time.")
        }
    }
}

/// The app's file registers how to perform each of its intents in-process (for omx_intent_run), and each perform() keeps
/// its last answer here (an IntentResult's value can't be read back). (goal 101, D-8959) Written once, by
/// omxIntentsRegisterOnce under the inbox's lock (the app's omxIntentsRegister writes it there), read only under that lock:
/// omx_intent_run looks its runner up before its Task starts and the Task holds the closure, never the dictionary.
public var omxIntentRunners: [String: (String) async -> String] = [:]
var intentLast: [String: String] = [:]
var intentsRegistered = false

/// The app's runners, registered the first time anything asks (later calls do nothing).
func omxIntentsRegisterOnce() {
    intentInbox.lock.withLock {
        if !intentsRegistered {
            omxIntentsRegister()
            intentsRegistered = true
        }
    }
}

/// The runner for an intent kind, read under the lock (nil: the app has none).
func omxIntentRunner(_ kind: String) -> ((String) async -> String)? {
    omxIntentsRegisterOnce()
    return intentInbox.lock.withLock { omxIntentRunners[kind] }
}

/// perform() keeps its answer for omx_intent_run (perform() calls may run at once: under the inbox's lock).
public func omxIntentKeep(_ kind: String, _ answer: String) {
    intentInbox.lock.withLock { intentLast[kind] = answer }
}

public func omxIntentLast(_ kind: String) -> String {
    return intentInbox.lock.withLock { intentLast[kind] ?? "" }
}

/// (goal 101) An intent's arguments as one JSON object: the generated intents (mojoui.appleintents.intents_swift) send the
/// action's name and this to the app, which checks it against the action's schema (mojoui.actions).
public func omxActionArgs(_ d: [String: Any]) -> String {
    guard JSONSerialization.isValidJSONObject(d), let data = try? JSONSerialization.data(withJSONObject: d, options: [.sortedKeys]),
          let s = String(data: data, encoding: .utf8) else { return "{}" }
    return s
}

/// (goal 101) A JSON object's members (an in-process run's arguments, omx_intent_run); [:] when it isn't one.
public func omxArgsFrom(_ s: String) -> [String: Any] {
    guard let data = s.data(using: .utf8), let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [:] }
    return o
}

@_cdecl("omx_intents_listen")
public func omx_intents_listen(_ on: Int) -> Int {
    intentInbox.lock.lock(); intentInbox.listening = on != 0; intentInbox.lock.unlock()
    omxIntentsRegisterOnce()
    return 0
}

@_cdecl("omx_intent_next")
public func omx_intent_next(_ out: Int, _ cap: Int, _ idOut: Int) -> Int {
    intentInbox.lock.lock(); defer { intentInbox.lock.unlock() }
    guard let (id, body) = intentInbox.pending.first else { return -1 }
    let bytes = Array(body.utf8)
    UnsafeMutablePointer<Int>(bitPattern: idOut)?.pointee = id
    if bytes.count <= cap { _ = omxCopyOut(bytes, out, cap); intentInbox.pending.removeFirst() }
    return bytes.count
}

@_cdecl("omx_intent_reply")
public func omx_intent_reply(_ id: Int, _ p: Int, _ n: Int) -> Int {
    let text = omxString(p, n)
    intentInbox.lock.lock()
    let c = intentInbox.waiting.removeValue(forKey: id)
    intentInbox.lock.unlock()
    guard let c = c else { return -1 }
    c.resume(returning: text)
    return 0
}

@_cdecl("omx_intent_run")
public func omx_intent_run(_ k: Int, _ kl: Int, _ t: Int, _ tl: Int) -> Int {
    let kind = omxString(k, kl), text = omxString(t, tl)
    let runner = omxIntentRunner(kind)  // (looked up here, on the caller's thread; the Task captures the closure: D-8959)
    return omxStart { s in
        guard let run = runner else {
            s.push(EV_ERROR, "this app has no intent '\(kind)'")
            return
        }
        s.push(EV_FINAL, await run(text))
    }
}
