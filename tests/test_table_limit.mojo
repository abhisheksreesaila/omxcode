# mojoui.tableroom on a server many people share (OMX_TABLE_MEMORY): a table is opened only when what it takes, measured by
# a process of its own, fits what one table may have and what is free; loads in progress count together; nothing changes
# where there's no limit. Needs hosts/validate_main.mojo built: MOJOUI_VALIDATE=build/omxplorer/web/validate
from std.os import makedirs, setenv, unsetenv
from std.testing import assert_equal, assert_true
from mojoui.csvio import read_table
from mojoui.clock import now_ns
from mojoui.shared import cgroup_free, count_add, memory_free, ensure_shared
from mojoui.tableroom import take_room, give_room, SLOT_ROOM


def refused(path: String) -> String:
    try:
        _ = read_table(path)
        return ""
    except e:
        return String(e)


def write(path: String, text: String) raises:
    with open(path, "w") as f:
        f.write(text)


def main() raises:
    ensure_shared()
    makedirs("build/s2/limit", exist_ok=True)
    var path = String("build/s2/limit/limit.csv")
    var head = String("c0")
    for k in range(1, 1000):
        head += ",c" + String(k)
    write(path, head + "\n" + "1\n" * 20_000)  # (44 KB; 20 million empty cells)
    _ = unsetenv("OMX_TABLE_MEMORY")
    assert_equal(refused(path), "", "no limit")
    _ = setenv("OMX_TABLE_MEMORY", String(200 << 20))
    var t0 = now_ns()
    assert_equal(refused(path), "limit.csv would take more than 200 MB of memory to open, the most this server gives one table")
    var first = now_ns() - t0
    t0 = now_ns()
    assert_true(refused(path) != "", "again")
    assert_true(now_ns() - t0 < first // 5, "measured once")
    write(path, head + "\n" + "1\n" * 200)  # (another file by the same name)
    assert_equal(refused(path), "", "measured again when it changed")
    assert_equal(count_add(SLOT_ROOM, 0), 0, "room not given back")
    write("build/s2/limit/bad.parquet", "PAR1 nothing PAR1")
    assert_true(refused("build/s2/limit/bad.parquet").find("as Parquet") > 0, refused("build/s2/limit/bad.parquet"))
    assert_true(refused("build/s2/limit/none.csv") != "", "not there")
    assert_equal(count_add(SLOT_ROOM, 0), 0, "room not given back by one that failed")
    # what others' loads have taken isn't there
    var kb = take_room(path)
    assert_true(kb > 0)
    var others = memory_free() // 1024
    _ = count_add(SLOT_ROOM, others)
    var busy = refused(path)
    assert_true(busy.startswith("This server hasn't the memory to open it right now"), busy)
    _ = count_add(SLOT_ROOM, -others)
    assert_equal(refused(path), "")
    give_room(kb)
    assert_equal(count_add(SLOT_ROOM, 0), 0)
    # a container's files in memory are taken back when asked for: free (audit round 3, M1)
    write("build/s2/limit/memory.max", String(512 << 20))
    write("build/s2/limit/memory.current", String(283 << 20))
    write("build/s2/limit/memory.stat", "anon 3145728\nfile 293601280\ninactive_anon 0\nactive_file 0\ninactive_file " + String(280 << 20) + "\n")
    assert_equal(cgroup_free("build/s2/limit") >> 20, 509)
    write("build/s2/limit/memory.max", "max")
    assert_equal(cgroup_free("build/s2/limit"), -1)
    print("table limit: ok")
