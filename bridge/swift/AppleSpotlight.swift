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
import SQLite3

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

// ---- (goal 101 review 2, D-8963) one sync, done wholly off the main thread
// omx_spotlight_sync(json) -> stream: FINAL {"indexed": [[id, revision], …], "removed": n, "wiped": bool} | ERROR why
//   json: {"domain", "scope", "wipe": bool, "remove": ["12", …], "db": path, "sql": "SELECT id, revision, title, kind, body, content …",
//          "pictures": path ("" none), "max_text": bytes}
// In a Task: the domain wiped (when asked), the scoped ids removed, then the query run on the app's SQLite file opened
// read-only (rows read as they are now: a note locked meanwhile isn't indexed), each row's pictures found in its content
// ("media/<name>") and their words read from the pictures file's plain table (picture_text, keyed by name), the text capped,
// and the items indexed in batches. The app's UI thread only builds the request.

func omxSqlText(_ st: OpaquePointer?, _ i: Int32) -> String {
    guard let p = sqlite3_column_text(st, i) else { return "" }
    return String(cString: p)
}

func omxPictureNames(_ content: String) -> [String] {
    var out: [String] = []
    let u = Array(content.utf8)
    let key = Array("media/".utf8)
    var i = 0
    while i + key.count <= u.count {
        if u[i] == key[0] && Array(u[i..<(i + key.count)]) == key {
            var k = i + key.count
            let start = k
            while k < u.count && k - start < 80 && ((u[k] >= 48 && u[k] <= 57) || (u[k] >= 65 && u[k] <= 90) || (u[k] >= 97 && u[k] <= 122) || u[k] == 46) { k += 1 }
            if k - start > 64, let name = String(bytes: u[start..<k], encoding: .utf8), !out.contains(name) { out.append(name) }
            i = k
        } else { i += 1 }
    }
    return out
}

func omxCap(_ s: String, _ max: Int) -> String {
    if s.utf8.count <= max { return s }
    var cut = max
    let u = Array(s.utf8)
    while cut > 0 && (u[cut] & 0xC0) == 0x80 { cut -= 1 }
    return String(decoding: u[0..<cut], as: UTF8.self)
}

struct OmxSyncRow { let id: Int; let rev: Int; let title: String; let kind: String; var text: String; let pictures: [String] }

@_cdecl("omx_spotlight_sync")
public func omx_spotlight_sync(_ j: Int, _ jl: Int) -> Int {
    let json = omxString(j, jl)
    return omxStart { s in
        guard let data = json.data(using: .utf8), let cfg = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let domain = cfg["domain"] as? String, let scope = cfg["scope"] as? String else {
            s.push(EV_ERROR, "the sync's request isn't JSON"); return
        }
        let index = CSSearchableIndex.default()
        let wipe = cfg["wipe"] as? Bool ?? false
        if s.isCancelled { return }
        if wipe {
            let e: Error? = await withCheckedContinuation { c in index.deleteSearchableItems(withDomainIdentifiers: [domain]) { c.resume(returning: $0) } }
            if let e = e { s.push(EV_ERROR, "Spotlight didn't wipe \(domain): \(e.localizedDescription)"); return }
        }
        if s.isCancelled { return }
        let remove = (cfg["remove"] as? [String] ?? []).map { scope + ":" + $0 }
        if !remove.isEmpty {
            let e: Error? = await withCheckedContinuation { c in index.deleteSearchableItems(withIdentifiers: remove) { c.resume(returning: $0) } }
            if let e = e { s.push(EV_ERROR, "Spotlight didn't remove \(remove.count): \(e.localizedDescription)"); return }
        }
        if s.isCancelled { return }
        // (goal 101 review 3, D-8971/D-8972) every row read and both statements and files closed BEFORE anything is awaited:
        // no read transaction (no SHARED lock) is ever held across a round trip to Spotlight, so the app's writers never wait
        // on this Task; a step that ends in anything but SQLITE_DONE is an ERROR (BUSY, IOERR, CORRUPT), never a partial FINAL
        var rows: [OmxSyncRow] = []
        let sql = cfg["sql"] as? String ?? ""
        let maxText = cfg["max_text"] as? Int ?? 65536
        if !sql.isEmpty, let path = cfg["db"] as? String {
            var db: OpaquePointer? = nil
            guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
                s.push(EV_ERROR, "the notes file didn't open read-only"); sqlite3_close(db); return
            }
            sqlite3_busy_timeout(db, 2000)
            var st: OpaquePointer? = nil
            guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else {
                let why = String(cString: sqlite3_errmsg(db)); sqlite3_close(db)
                s.push(EV_ERROR, "the sync's query failed: \(why)"); return
            }
            var rc = sqlite3_step(st)
            while rc == SQLITE_ROW {
                if s.isCancelled { sqlite3_finalize(st); sqlite3_close(db); return }
                rows.append(OmxSyncRow(id: Int(sqlite3_column_int64(st, 0)), rev: Int(sqlite3_column_int64(st, 1)), title: omxSqlText(st, 2),
                                       kind: omxSqlText(st, 3), text: omxCap(omxSqlText(st, 4), maxText), pictures: omxPictureNames(omxSqlText(st, 5))))
                rc = sqlite3_step(st)
            }
            let why = String(cString: sqlite3_errmsg(db))
            sqlite3_finalize(st)
            sqlite3_close(db)
            if rc != SQLITE_DONE { s.push(EV_ERROR, "the notes file couldn't be read whole (SQLite \(rc): \(why))"); return }
            if let pp = cfg["pictures"] as? String, !pp.isEmpty, rows.contains(where: { !$0.pictures.isEmpty }) {
                var pics: OpaquePointer? = nil
                if sqlite3_open_v2(pp, &pics, SQLITE_OPEN_READONLY, nil) == SQLITE_OK {
                    sqlite3_busy_timeout(pics, 2000)
                    var ps: OpaquePointer? = nil
                    if sqlite3_prepare_v2(pics, "SELECT words FROM picture_text WHERE name = ?", -1, &ps, nil) == SQLITE_OK {
                        for k in rows.indices where !rows[k].pictures.isEmpty {
                            for name in rows[k].pictures {
                                sqlite3_bind_text(ps, 1, name, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                                let prc = sqlite3_step(ps)
                                if prc == SQLITE_ROW { rows[k].text = omxCap(rows[k].text + "\n" + omxSqlText(ps, 0), maxText) }
                                sqlite3_reset(ps)  // (the read ends here: no lock kept between lookups)
                                if prc != SQLITE_ROW && prc != SQLITE_DONE {
                                    let w = String(cString: sqlite3_errmsg(pics)); sqlite3_finalize(ps); sqlite3_close(pics)
                                    s.push(EV_ERROR, "the pictures' words couldn't be read (SQLite \(prc): \(w))"); return
                                }
                            }
                        }
                    }
                    sqlite3_finalize(ps)
                }
                sqlite3_close(pics)
            }
        }
        var indexed: [[Int]] = []
        var batch: [CSSearchableItem] = []
        for (k, r) in rows.enumerated() {
            let a = CSSearchableItemAttributeSet(contentType: UTType.text)
            a.title = r.title
            a.textContent = r.text
            a.contentDescription = String(r.text.prefix(300))
            a.kind = r.kind
            batch.append(CSSearchableItem(uniqueIdentifier: scope + ":" + String(r.id), domainIdentifier: domain, attributeSet: a))
            indexed.append([r.id, r.rev])
            if batch.count >= 100 || k == rows.count - 1 {
                if s.isCancelled { return }
                let items = batch
                batch = []
                let e: Error? = await withCheckedContinuation { c in index.indexSearchableItems(items) { c.resume(returning: $0) } }
                if let e = e { s.push(EV_ERROR, "Spotlight didn't take the items: \(e.localizedDescription)"); return }
            }
        }
        if s.isCancelled { return }
        let out: [String: Any] = ["indexed": indexed, "removed": remove.count, "wiped": wipe]
        if let d = try? JSONSerialization.data(withJSONObject: out), let t = String(data: d, encoding: .utf8) { s.push(EV_FINAL, t) }
        else { s.push(EV_ERROR, "the sync's answer couldn't be written") }
    }
}
