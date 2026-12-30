# mojoui.tableroom on a server many people share (OMX_TABLE_MEMORY): a table is opened only when what it takes, measured by
# a process of its own, fits what one table may have and what is free; loads in progress count together; nothing changes
# where there's no limit. Needs hosts/validate_main.mojo built: MOJOUI_VALIDATE=build/omxplorer/web/validate
from std.os.path import exists
from std.os import getenv, makedirs, setenv, unsetenv
from std.python import Python
from std.time import sleep
from std.testing import assert_equal, assert_true
from omxcore import scan_parquet
from mojoui.csvio import read_table
from mojoui.clock import now_ns
from mojoui.hfcache import hf_snapshot
from mojoui.omxfile import open_omx, save_omx
from mojoui.sheet import Sheet
from mojoui.shared import cgroup_free, count_add, memory_free, ensure_shared
from mojoui.procstat import status_kb
from mojoui.tableroom import hold_table, SLOT_ROOM


def refused(path: String) -> String:
    try:
        _ = read_table(path)
        return ""
    except e:
        return String(e)


def write(path: String, text: String) raises:
    with open(path, "w") as f:
        f.write(text)


def opened(path: String) -> String:
    """A saved workbook opened: "streamed", "whole", or why not."""
    try:
        return "streamed" if open_omx(path, False).streamed() else "whole"
    except e:
        return String(e)


def main() raises:
    # a pool names its datasets: where others share the app a folder is opened only inside the Hugging Face cache (audit
    # round 5, 1); on your own computer it's your folder, wherever you keep it
    makedirs("build/s2/limit/hub/datasets--a--b/snapshots/1", exist_ok=True)
    makedirs("build/s2/limit/hub/datasets--a--b/refs", exist_ok=True)
    makedirs("build/s2/limit/hub-not/a", exist_ok=True)
    write("build/s2/limit/hub/datasets--a--b/refs/main", "1")
    _ = setenv("HF_HUB_CACHE", "build/s2/limit/hub")
    assert_true(hf_snapshot("a/b").endswith("datasets--a--b/snapshots/1"))
    assert_true(hf_snapshot("build/s2/limit/hub/datasets--a--b/snapshots/1").endswith("hub/datasets--a--b/snapshots/1"))
    assert_equal(hf_snapshot("build/s2/limit/hub-not/a"), "build/s2/limit/hub-not/a")
    for who in ["MOJOUI_PUBLIC", "OMX_SERVER"]:
        _ = setenv(who, "1")
        assert_true(hf_snapshot("a/b").endswith("datasets--a--b/snapshots/1"))
        assert_true(hf_snapshot("build/s2/limit/hub/datasets--a--b/snapshots/1").endswith("hub/datasets--a--b/snapshots/1"))
        for name in ["/etc", "build/s2/limit/hub-not/a", "build/s2/limit/hub/../hub-not/a", ".", "/"]:
            var got = String("")
            try:
                got = hf_snapshot(name)
            except e:
                assert_true(String(e).find("isn't in the Hugging Face cache").or_else(-1) > 0, String(e))
            assert_equal(got, "", who)
        _ = unsetenv(who)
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
    assert_equal(refused("build/s2/limit/bad.parquet"), "bad.parquet can't be opened: the Parquet footer length is wrong (corrupt file)")
    assert_true(refused("build/s2/limit/none.csv") != "", "not there")
    assert_equal(count_add(SLOT_ROOM, 0), 0, "room not given back by one that failed")
    # a file that fitted can be another one by its next opening without its size or times saying so: what is written through a
    # mapping whose pages are dirty already changes neither (audit round 6, 1); on tmpfs they stay dirty
    var shm = Python.dict()
    shm["bad"] = head + "\n" + "1\n" * 20_000
    _ = Python.import_module("builtins").exec("""
import mmap, os, tempfile
folder = tempfile.mkdtemp(dir="/dev/shm")
path = folder + "/same.csv"
bad = bad.encode()
f = open(path, "wb+")
f.write(b"1\\n" * (len(bad) // 2) + b"1" * (len(bad) % 2))
f.flush()
m = mmap.mmap(f.fileno(), 0)
m[:] = m[:]
marks = lambda: str([getattr(os.stat(path), k) for k in ("st_ino", "st_size", "st_mtime_ns", "st_ctime_ns")])
""", shm)
    var same = String(py=shm["path"])
    sleep(0.1)
    var marks = String(py=shm["marks"]())
    var once = refused(same)
    _ = Python.import_module("builtins").exec("m[:] = bad", shm)
    var twice = refused(same)
    var kept = marks == String(py=shm["marks"]())
    _ = Python.import_module("builtins").exec("m.close(); f.close(); os.remove(path); os.rmdir(folder)", shm)
    assert_equal(once, "")
    assert_true(kept, "its size and times say it's another file: this shows nothing")
    assert_equal(twice, "same.csv would take more than 200 MB of memory to open, the most this server gives one table")
    # what others' loads have taken isn't there
    var held = hold_table(path)
    assert_true(held.kb > 0 and held.path != path and held.path.endswith("/limit.csv"))
    var copy = held.path
    var others = memory_free() // 1024
    _ = count_add(SLOT_ROOM, others)
    var busy = refused(path)
    assert_true(busy.startswith("This server hasn't the memory to open it right now"), busy)
    _ = count_add(SLOT_ROOM, -others)
    assert_equal(refused(path), "")
    held.let_go()
    assert_true(not exists(copy), "the copy stayed")
    assert_equal(count_add(SLOT_ROOM, 0), 0)
    # a container's files in memory are taken back when asked for: free (audit round 3, M1)
    write("build/s2/limit/memory.max", String(512 << 20))
    write("build/s2/limit/memory.current", String(283 << 20))
    write("build/s2/limit/memory.stat", "anon 3145728\nfile 293601280\ninactive_anon 0\nactive_file 0\ninactive_file " + String(280 << 20) + "\n")
    assert_equal(cgroup_free("build/s2/limit") >> 20, 509)
    write("build/s2/limit/memory.max", "max")
    assert_equal(cgroup_free("build/s2/limit"), -1)
    var py = Python.import_module("builtins")
    var env = Python.dict()
    _ = py.exec("""
import os, pyarrow as pa, pyarrow.parquet as pq, random
d = "build/s2/limit/"
r = random.Random(1)
w = None
for g in range(24):  # 24 row groups of 4 MB
    t = pa.table({"n": pa.array(memoryview(r.randbytes(4 << 20)).cast("q").tolist(), pa.int64())})
    w = w or pq.ParquetWriter(d + "big.parquet", t.schema, compression="none", use_dictionary=False)
    w.write_table(t)
w.close()
w = None
for g in range(24):  # the second group: 160 MB of values in 200 KB
    t = pa.table({"n": pa.array([g] * 20_000_000, pa.int64()) if g == 1 else pa.array(memoryview(r.randbytes(4 << 20)).cast("q").tolist(), pa.int64())})
    w = w or pq.ParquetWriter(d + "lump.parquet", t.schema, compression="none")
    w.write_table(t, row_group_size=20_000_000)
w.close()
with open(d + "says_no", "w") as f:
    f.write("#!/bin/sh\\necho x >> build/s2/limit/asked\\necho 'not a table: no room for 9 GB'\\necho '0 rows, 0 columns, 0 KB once read'\\nexit 1\\n")
os.chmod(d + "says_no", 0o755)
with open(d + "killed", "w") as f:
    f.write("#!/bin/sh\\necho x >> build/s2/limit/asked_killed\\nkill -9 $$\\n")
os.chmod(d + "killed", 0o755)
open(d + "asked_killed", "w").close()
open(d + "asked", "w").close()
""", env)
    # a saved workbook is Parquet too: a big one is read a row group at a time, so its size alone refuses nothing (review round 3)
    _ = setenv("OMX_STREAM_ROWS", "1000000")
    _ = unsetenv("OMX_TABLE_MEMORY")
    save_omx("build/s2/limit/big.omx", Sheet(scan_parquet("build/s2/limit/big.parquet")))
    _ = setenv("OMX_TABLE_MEMORY", String(64 << 20))
    assert_true(Int(py=py.len(py.open("build/s2/limit/big.omx", "rb").read())) > 80 << 20, "a file bigger than the limit")
    assert_equal(opened("build/s2/limit/big.omx"), "streamed")
    assert_equal(refused("build/s2/limit/big.parquet"), "")
    assert_true(refused("build/s2/limit/lump.parquet").find("would take more than 64 MB of memory to open").or_else(-1) > 0, "one group is too big: " + refused("build/s2/limit/lump.parquet"))
    _ = unsetenv("OMX_STREAM_ROWS")
    _ = py.exec("import shutil; shutil.copy('build/s2/limit/big.omx', 'build/s2/limit/whole.omx')", env)  # (big.omx is measured already)
    assert_true(opened("build/s2/limit/whole.omx").find("would take more than 64 MB of memory to open").or_else(-1) > 0, "read whole it doesn't fit: " + opened("build/s2/limit/whole.omx"))
    # a file its measure couldn't read isn't read here either, and says why: "0 KB" is no measure (review round 3)
    var validate = getenv("MOJOUI_VALIDATE")
    _ = setenv("MOJOUI_VALIDATE", "build/s2/limit/says_no")
    write("build/s2/limit/fine.csv", "a,b\n1,2\n")
    sleep(0.1)  # (a file changed a moment ago isn't remembered: it could change again within the clock's tick)
    for _ in range(2):
        assert_equal(refused("build/s2/limit/fine.csv"), "fine.csv can't be opened: no room for 9 GB")
    assert_equal(Int(py=py.len(py.open("build/s2/limit/asked").readlines())), 1, "refused once: a file that can't be read isn't tried again until it changes (audit round 4, M1)")
    sleep(0.1)
    write("build/s2/limit/fine.csv", "a,b\n1,2\n3,4\n")
    # a checker killed from outside (the kernel's, when memory ran short) says nothing of the file: not remembered (review round 6)
    _ = setenv("MOJOUI_VALIDATE", "build/s2/limit/killed")
    sleep(0.1)
    for _ in range(2):
        assert_equal(refused("build/s2/limit/fine.csv"), "fine.csv couldn't be checked right now: try again in a moment")
    assert_equal(Int(py=py.len(py.open("build/s2/limit/asked_killed").readlines())), 2, "asked again: a busy machine's refusal isn't the file's")
    _ = setenv("MOJOUI_VALIDATE", validate)
    write("build/s2/limit/fine.csv", "a,b\n1,2\n5,6\n")
    assert_equal(refused("build/s2/limit/fine.csv"), "", "and it opens once it has changed and can be measured")
    # a streamed sheet goes on from the server's copy when the file is cut short (audit round 4, H1)
    _ = setenv("OMX_STREAM_ROWS", "1000000")
    var imp = read_table("build/s2/limit/big.parquet")
    var far = Sheet(imp.scan.value(), False)
    imp.let_go()
    _ = py.exec("import os\nlast = pq.ParquetFile('build/s2/limit/big.parquet').read_row_group(23)['n'][-1].as_py()\nos.truncate('build/s2/limit/big.parquet', 1000)", env)
    assert_equal(Int(far.value(0, far.rows() - 1)), Int(py=env["last"]), "the last row of a file cut short since")
    _ = unsetenv("OMX_STREAM_ROWS")
    _ = setenv("OMX_OPEN_MAX", String(10 << 20))
    assert_true(opened("build/s2/limit/big.omx").endswith("big.omx is over 10 MB, the largest file this server opens"), opened("build/s2/limit/big.omx"))
    _ = unsetenv("OMX_OPEN_MAX")
    # a copy leaves the disk its room, a small one too: many small ones filled it (audit round 5, 3)
    _ = setenv("OMX_DISK_LEAVES", String(1 << 60))
    assert_equal(refused("build/s2/limit/fine.csv"), "there is no room on this server's disk to open fine.csv right now")
    _ = unsetenv("OMX_DISK_LEAVES")
    assert_equal(refused("build/s2/limit/fine.csv"), "")
    assert_equal(count_add(SLOT_ROOM, 0), 0)
    # what a process holds, whatever the size of the machine's memory pages (review round 3)
    var now = status_kb("VmRSS", Int(py=Python.import_module("os").getpid()))
    var pages = Int(py=py.int(py.open("/proc/self/statm").read().split()[1]) * Python.import_module("os").sysconf("SC_PAGE_SIZE") // 1024)
    assert_true(abs(now - pages) < 8 << 10 and now > 1000, String(now) + " KB, " + String(pages) + " KB by its pages")
    _ = py.exec("import os\nfor f in ('big.parquet', 'big.omx', 'whole.omx', 'lump.parquet'): os.remove('build/s2/limit/' + f)", env)
    print("table limit: ok")
