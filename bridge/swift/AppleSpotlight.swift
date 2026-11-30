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

func omxPictureNamesIn(_ p: UnsafePointer<UInt8>, _ count: Int) -> [String] {
    // ("media/<name>" in a note's content, scanned in place: no copy of a 12 MB canvas, no allocation per byte; review 4)
    var out: [String] = []
    let key: [UInt8] = Array("media/".utf8)
    var i = 0
    while i + key.count <= count {
        if p[i] == 109 && p[i + 1] == 101 && p[i + 2] == 100 && p[i + 3] == 105 && p[i + 4] == 97 && p[i + 5] == 47 {  // "media/"
            var k = i + key.count
            let start = k
            while k < count && k - start < 80 && ((p[k] >= 48 && p[k] <= 57) || (p[k] >= 65 && p[k] <= 90) || (p[k] >= 97 && p[k] <= 122) || p[k] == 46) { k += 1 }
            if k - start > 64 {
                let name = String(decoding: UnsafeBufferPointer(start: p + start, count: k - start), as: UTF8.self)
                if !out.contains(name) { out.append(name) }
            }
            i = k
        } else { i += 1 }
    }
    return out
}

func omxPictureNames(_ content: String) -> [String] {
    var c = content
    return c.withUTF8 { b in b.count == 0 ? [] : omxPictureNamesIn(b.baseAddress!, b.count) }
}

func omxColumnPictureNames(_ st: OpaquePointer?, _ col: Int32) -> [String] {
    guard let raw = sqlite3_column_text(st, col) else { return [] }
    return omxPictureNamesIn(raw, Int(sqlite3_column_bytes(st, col)))
}

func omxCap(_ s: String, _ max: Int) -> String {
    if s.utf8.count <= max { return s }
    var cut = max
    let u = Array(s.utf8)
    while cut > 0 && (u[cut] & 0xC0) == 0x80 { cut -= 1 }
    return String(decoding: u[0..<cut], as: UTF8.self)
}

struct OmxSyncRow { let id: Int; let rev: Int; let title: String; let kind: String; var text: String; let pictures: [String] }

/// (goal 101 review 4, D-8983) One page of notes after `after` (keyset: `?1` = the last id, `?2` = the page size), the database
/// opened read-only and closed again before returning: (the rows that match, the last id read, rows read) or an error.
func omxReadPage(_ path: String, _ sql: String, after: Int, page: Int, maxText: Int, matches: (Int, [String]) -> Bool) -> ([OmxSyncRow], Int, Int, String?) {
    var db: OpaquePointer? = nil
    guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { sqlite3_close(db); return ([], after, 0, "the notes file didn't open read-only") }
    defer { sqlite3_close(db) }
    sqlite3_busy_timeout(db, 2000)
    var st: OpaquePointer? = nil
    guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return ([], after, 0, "the sync's query failed: \(String(cString: sqlite3_errmsg(db)))") }
    defer { sqlite3_finalize(st) }
    sqlite3_bind_int64(st, 1, Int64(after))
    sqlite3_bind_int64(st, 2, Int64(page))
    var rows: [OmxSyncRow] = []
    var last = after, n = 0
    var rc = sqlite3_step(st)
    while rc == SQLITE_ROW {
        let id = Int(sqlite3_column_int64(st, 0))
        last = max(last, id)
        n += 1
        let names = omxColumnPictureNames(st, 5)
        if matches(id, names) {
            rows.append(OmxSyncRow(id: id, rev: Int(sqlite3_column_int64(st, 1)), title: omxSqlText(st, 2), kind: omxSqlText(st, 3),
                                   text: omxCap(omxSqlText(st, 4), maxText), pictures: names))
        }
        rc = sqlite3_step(st)
    }
    if rc != SQLITE_DONE { return ([], after, n, "the notes file couldn't be read whole (SQLite \(rc): \(String(cString: sqlite3_errmsg(db))))") }
    return (rows, last, n, nil)
}

/// The words of the rows' pictures from the pictures file (opened read-only and closed before returning); nil, or why not.
func omxAddPictureWords(_ rows: inout [OmxSyncRow], _ path: String, maxText: Int, cancelled: () -> Bool) -> String? {
    if path.isEmpty || !rows.contains(where: { !$0.pictures.isEmpty }) { return nil }
    var pics: OpaquePointer? = nil
    guard sqlite3_open_v2(path, &pics, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { sqlite3_close(pics); return "the pictures' words file didn't open" }
    defer { sqlite3_close(pics) }
    sqlite3_busy_timeout(pics, 2000)
    var ps: OpaquePointer? = nil
    guard sqlite3_prepare_v2(pics, "SELECT words FROM picture_text WHERE name = ?", -1, &ps, nil) == SQLITE_OK else {
        return "the pictures' words couldn't be read: \(String(cString: sqlite3_errmsg(pics)))"
    }
    defer { sqlite3_finalize(ps) }
    for k in rows.indices where !rows[k].pictures.isEmpty {
        if cancelled() { return "cancelled" }
        for name in rows[k].pictures {
            sqlite3_bind_text(ps, 1, name, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            let prc = sqlite3_step(ps)
            if prc == SQLITE_ROW { rows[k].text = omxCap(rows[k].text + "\n" + omxSqlText(ps, 0), maxText) }
            sqlite3_reset(ps)  // (the read ends here: no lock kept between lookups)
            if prc != SQLITE_ROW && prc != SQLITE_DONE { return "the pictures' words couldn't be read (SQLite \(prc): \(String(cString: sqlite3_errmsg(pics))))" }
        }
    }
    return nil
}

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
        // (goal 101 review 4, D-8983) pages of ~100 notes by keyset: read and close both files, then flush that page to Spotlight,
        // then the next page; memory stays at a page, no lock is held across an await. A note is indexed when the request
        // names all, names its id, or one of its own pictures is in the set of new pictures (D-8982: a set, never SQL).
        var indexed: [[Int]] = []
        var read = 0
        let sql = cfg["sql"] as? String ?? ""
        if !sql.isEmpty, let path = cfg["db"] as? String {
            let all = cfg["all"] as? Bool ?? false
            let ids = Set((cfg["ids"] as? [Int]) ?? [])
            let picSet = Set((cfg["pictures"] as? [String]) ?? [])
            let picsPath = cfg["pictures_db"] as? String ?? ""
            let maxText = cfg["max_text"] as? Int ?? 65536
            let pageSize = max(1, cfg["page"] as? Int ?? 100)
            var after = Int(Int64.min)
            while true {
                if s.isCancelled { return }
                let (rowsRead, last, n, err) = omxReadPage(path, sql, after: after, page: pageSize, maxText: maxText) { id, names in
                    all || ids.contains(id) || (!picSet.isEmpty && names.contains(where: { picSet.contains($0) }))
                }
                if let e = err { s.push(EV_ERROR, e); return }
                read += n
                var rows = rowsRead
                if let e = omxAddPictureWords(&rows, picsPath, maxText: maxText, cancelled: { s.isCancelled }) {
                    if e != "cancelled" { s.push(EV_ERROR, e) }
                    return
                }
                if !rows.isEmpty {
                    if s.isCancelled { return }
                    var items: [CSSearchableItem] = []
                    for r in rows {
                        let a = CSSearchableItemAttributeSet(contentType: UTType.text)
                        a.title = r.title
                        a.textContent = r.text
                        a.contentDescription = String(r.text.prefix(300))
                        a.kind = r.kind
                        items.append(CSSearchableItem(uniqueIdentifier: scope + ":" + String(r.id), domainIdentifier: domain, attributeSet: a))
                        indexed.append([r.id, r.rev])
                    }
                    let e: Error? = await withCheckedContinuation { c in index.indexSearchableItems(items) { c.resume(returning: $0) } }
                    if let e = e { s.push(EV_ERROR, "Spotlight didn't take the items: \(e.localizedDescription)"); return }
                }
                if n < pageSize { break }
                after = last
            }
        }
        if s.isCancelled { return }
        // (review 4, D-8987) ids asked for but not indexed (locked or deleted by the time this read them): taken out, so an older
        // version of a note locked meanwhile never stays searchable
        var gone: [Int] = []
        if !(cfg["all"] as? Bool ?? false) {
            let done = Set(indexed.map { $0[0] })
            gone = ((cfg["ids"] as? [Int]) ?? []).filter { !done.contains($0) }
            if !gone.isEmpty {
                let e: Error? = await withCheckedContinuation { c in index.deleteSearchableItems(withIdentifiers: gone.map { scope + ":" + String($0) }) { c.resume(returning: $0) } }
                if let e = e { s.push(EV_ERROR, "Spotlight didn't remove \(gone.count) locked or deleted: \(e.localizedDescription)"); return }
            }
        }
        if s.isCancelled { return }
        let out: [String: Any] = ["indexed": indexed, "removed": remove.count, "gone": gone, "wiped": wipe, "read": read]
        if let d = try? JSONSerialization.data(withJSONObject: out), let t = String(data: d, encoding: .utf8) { s.push(EV_FINAL, t) }
        else { s.push(EV_ERROR, "the sync's answer couldn't be written") }
    }
}
