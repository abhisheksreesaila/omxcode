# consoled: GET /admin/pulls lists the downloads (the status bar and `omxc pulls` read it), newest first; /admin/pulls/{id}
# is one of them. The list was empty from the day it was written: a bound "-1" is text, and no text is below 0 to SQLite.
#   scripts/mojo_flare.sh build -I examples/consoled tests/test_consoled_pulls.mojo -o build/test_consoled_pulls
from std.os import remove
from std.os.path import exists
from std.testing import assert_equal
from mojoui.json import Json
from store import Store
from views import pulls_json


def names(text: String) raises -> String:
    var j = Json.parse(text)
    var at = j.get(0, "pulls") if j.get(0, "pulls") >= 0 else 0
    var out = String("")
    for k in range(j.size(at)):
        out += j.text(j.get(j.at(at, k), "name")) + " " + j.text(j.get(j.at(at, k), "status")) + ";"
    return out


def main() raises:
    var path = String("/tmp/omx-test-pulls.db")
    for p in [path, path + "-wal", path + "-shm"]:
        if exists(p):
            remove(p)
    var store = Store(path)
    assert_equal(names(pulls_json(store)), "")
    for n in ["one", "two"]:
        _ = store.db.run("INSERT INTO pulls (ref, name, status, step, message, started_at, files, details, total_bytes) VALUES (?, ?, ?, 'download', '', 1, ?, '{}', 10)",
                         [String(n), String(n), "done" if n == "one" else "running", '[{"name": "a", "size": 10, "done": 5}]'])
    assert_equal(names(pulls_json(store)), "two running;one done;")
    assert_equal(names(pulls_json(store, 1)), "one done;")
    print("consoled pulls: ok")
