# mojoui.http_android's reply wire format (goal 89 M1): what MojoActivity.http writes and decode_reply reads, checked on
# Linux (the JNI call itself runs on the emulator: docs/goals/89-check.py M4A). `mojo run -I . tests/test_android_wire.mojo`.

from mojoui.http import Request
from mojoui.http_android import decode_reply, header_block


def check(name: String, ok: Bool, detail: String = "") -> Bool:
    print(("PASS " if ok else "FAIL ") + name + ("  " + detail if detail != "" else ""))
    return ok


def wire(text: String) -> List[UInt8]:
    var b = List[UInt8]()
    for c in text.as_bytes():
        b.append(c)
    return b^


def main() raises:
    var ok = True
    var r = decode_reply(wire("MOJOHTTP 1\n200\n\ncontent-type: application/json; charset=utf-8\nx-two: a, b\n\n{\"ok\": true}"))
    ok = check("a 200 with headers and a body", r.status == 200 and r.error == "" and r.text() == "{\"ok\": true}"
               and r.header("content-type") == "application/json; charset=utf-8" and r.header("x-two") == "a, b", r.text()) and ok
    var blank = wire("MOJOHTTP 1\n201\n\nX-Mixed: Case\n\nline one\n\n\nline four\n")
    r = decode_reply(blank)
    ok = check("a body with blank lines kept whole; names lower-cased", r.status == 201 and r.text() == "line one\n\n\nline four\n"
               and r.header("x-mixed") == "Case", r.text()) and ok
    var bin = wire("MOJOHTTP 1\n200\n\n\n")
    for v in [0, 10, 13, 255, 128, 10, 10, 0]:
        bin.append(UInt8(v))
    r = decode_reply(bin)
    ok = check("a binary body byte for byte", r.status == 200 and len(r.body) == 8 and r.body[0] == 0 and r.body[3] == 255 and r.body[7] == 0,
               String(len(r.body)) + " bytes") and ok
    r = decode_reply(wire("MOJOHTTP 1\n404\n\n\nnot here"))
    ok = check("a 404 is a reply, not an error", r.status == 404 and r.error == "" and r.text() == "not here") and ok
    r = decode_reply(wire("MOJOHTTP 1\n0\ntimed out after 15000 ms\n\n"))
    ok = check("no reply carries why", r.status == 0 and r.error == "timed out after 15000 ms", r.error) and ok
    r = decode_reply(wire("MOJOHTTP 1\n0\nUnknownHostException: Unable to resolve host \"nowhere.invalid\"\n\n"))
    ok = check("a lookup failure carries why", r.status == 0 and "nowhere.invalid" in r.error, r.error) and ok
    r = decode_reply(wire("MOJOHTTP 1\n200\n\ncontent-type: text/plain\n"))
    ok = check("headers cut short are an error", r.status == 0 and "cut short" in r.error, r.error) and ok
    r = decode_reply(wire("MOJOHTTP 1\n200"))
    ok = check("a reply cut after its status is an error", r.status == 0 and "cut short" in r.error, r.error) and ok
    r = decode_reply(wire("HTTP/1.1 200 OK\r\n\r\n"))
    ok = check("another format is refused", r.status == 0 and r.error != "", r.error) and ok
    r = decode_reply(wire("MOJOHTTP 1\nabc\n\n\n"))
    ok = check("a status that isn't a number is an error", r.status == 0 and "no status" in r.error, r.error) and ok
    r = decode_reply(List[UInt8]())
    ok = check("nothing at all is an error", r.status == 0 and r.error != "") and ok
    var req = Request.get(1, "https://api.open-meteo.com/v1/forecast").header("Accept", "application/json").header("X-A", "1")
    ok = check("the request's headers as name/value lines", header_block(req) == "Accept\napplication/json\nX-A\n1\n", header_block(req)) and ok
    print("ANDROID WIRE TESTS PASS" if ok else "ANDROID WIRE TESTS FAIL")
    if not ok:
        raise Error("android wire tests failed")
