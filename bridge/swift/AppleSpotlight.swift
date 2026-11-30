// macOS Spotlight for omxcode apps (goal 101, mojoui.applespotlight): an app's items in the system's search index (Core
// Spotlight), so Spotlight finds them and opening a result opens the item in the app (the AppKit host's
// application:continueUserActivity: → the app's opener action, mojoui.actions); and the item open now as the app's current
// NSUserActivity (Handoff, Siri's "this"). Nothing here needs a permission or an entitlement for a non-sandboxed app.
//   omx_spotlight_ok() -> 1 when the index takes items here, else 0
//   omx_spotlight_index(json, domain) -> stream: FINAL "<n> indexed" | ERROR why
//        json: [{"id": "12", "title": "…", "text": "…", "kind": "Page"}] (text: the words Spotlight matches)
//   omx_spotlight_remove(json, domain) -> stream: json ["12", …]; [] removes the whole domain
//   omx_spotlight_query(words) -> stream: FINAL this app's item ids holding the words, one per line (CSSearchQuery: the
//        system index, read back: proves the items are in it)
//   omx_activity_current(type, title, id) -> 0: the app's current activity (eligible for Handoff); "" type: none
//   omx_activity_title(0, out, cap) -> bytes of the current activity's "type\ttitle\tid"
import Foundation
import AppKit
import CoreSpotlight
import UniformTypeIdentifiers

@_cdecl("omx_spotlight_ok")
public func omx_spotlight_ok() -> Int {
    return CSSearchableIndex.isIndexingAvailable() ? 1 : 0
}

@_cdecl("omx_spotlight_index")
public func omx_spotlight_index(_ j: Int, _ jl: Int, _ d: Int, _ dl: Int) -> Int {
    let json = omxString(j, jl), domain = omxString(d, dl)
    return omxStart { s in
        guard let data = json.data(using: .utf8), let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            s.push(EV_ERROR, "the items aren't a JSON array of objects"); return
        }
        var items: [CSSearchableItem] = []
        for r in rows {
            guard let id = r["id"] as? String, !id.isEmpty else { continue }
            let a = CSSearchableItemAttributeSet(contentType: UTType.text)
            a.title = r["title"] as? String
            let text = r["text"] as? String ?? ""
            a.textContent = text
            a.contentDescription = String(text.prefix(300))
            if let k = r["kind"] as? String { a.kind = k }
            items.append(CSSearchableItem(uniqueIdentifier: id, domainIdentifier: domain.isEmpty ? nil : domain, attributeSet: a))
        }
        let err: Error? = await withCheckedContinuation { c in
            CSSearchableIndex.default().indexSearchableItems(items) { e in c.resume(returning: e) }
        }
        if let e = err { s.push(EV_ERROR, "Spotlight didn't take the items: \(e.localizedDescription)") }
        else { s.push(EV_FINAL, "\(items.count) indexed") }
    }
}

@_cdecl("omx_spotlight_remove")
public func omx_spotlight_remove(_ j: Int, _ jl: Int, _ d: Int, _ dl: Int) -> Int {
    let json = omxString(j, jl), domain = omxString(d, dl)
    return omxStart { s in
        let ids = ((try? JSONSerialization.jsonObject(with: json.data(using: .utf8) ?? Data())) as? [String]) ?? []
        let err: Error? = await withCheckedContinuation { c in
            if ids.isEmpty {
                CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [domain]) { e in c.resume(returning: e) }
            } else {
                CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: ids) { e in c.resume(returning: e) }
            }
        }
        if let e = err { s.push(EV_ERROR, "Spotlight didn't remove them: \(e.localizedDescription)") }
        else { s.push(EV_FINAL, "\(ids.count) removed") }
    }
}

final class QueryBox { let lock = NSLock(); var ids: [String] = [] }

@_cdecl("omx_spotlight_query")
public func omx_spotlight_query(_ w: Int, _ wl: Int) -> Int {
    let words = omxString(w, wl).replacingOccurrences(of: "\\", with: "").replacingOccurrences(of: "\"", with: "")
    return omxStart { s in
        let parts = words.split(separator: " ").map(String.init).filter { !$0.isEmpty }
        if parts.isEmpty { s.push(EV_FINAL, ""); return }
        let q = parts.map { "(textContent == \"*\($0)*\"cd || title == \"*\($0)*\"cd)" }.joined(separator: " && ")
        let box = QueryBox()
        let query = CSSearchQuery(queryString: q, attributes: ["title"])
        query.foundItemsHandler = { items in box.lock.withLock { box.ids += items.map { $0.uniqueIdentifier } } }
        let err: Error? = await withCheckedContinuation { c in
            query.completionHandler = { e in c.resume(returning: e) }
            query.start()
        }
        if let e = err { s.push(EV_ERROR, "Spotlight's query failed: \(e.localizedDescription)"); return }
        s.push(EV_FINAL, box.lock.withLock { box.ids.joined(separator: "\n") })
    }
}

var omxActivity: NSUserActivity? = nil
var omxActivityLine = ""

@_cdecl("omx_activity_current")
public func omx_activity_current(_ t: Int, _ tl: Int, _ n: Int, _ nl: Int, _ i: Int, _ il: Int) -> Int {
    let type = omxString(t, tl), title = omxString(n, nl), id = omxString(i, il)
    let set = {
        omxActivity?.invalidate()
        omxActivity = nil
        omxActivityLine = ""
        if type.isEmpty { return }
        let a = NSUserActivity(activityType: type)
        a.title = title
        a.userInfo = ["id": id]
        a.requiredUserInfoKeys = ["id"]
        a.isEligibleForHandoff = true
        a.becomeCurrent()
        omxActivity = a
        omxActivityLine = "\(type)\t\(title)\t\(id)"
    }
    if Thread.isMainThread { set() } else { DispatchQueue.main.sync(execute: set) }
    return 0
}

@_cdecl("omx_activity_title")
public func omx_activity_title(_ n: Int, _ out: Int, _ cap: Int) -> Int {  // (n unused: swift_text_n's shape)
    return omxCopyOut(Array(omxActivityLine.utf8), out, cap)
}
