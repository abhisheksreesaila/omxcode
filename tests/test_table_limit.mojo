# mojoui.csvio.read_table on a server many people share (OMX_TABLE_MAX_BYTES): a text table over the limit is refused by
# name before it is read; without a limit, or for a job that asks for the whole table, nothing changes.
from std.os import setenv, unsetenv
from std.testing import assert_equal, assert_true
from omxcore import JobCtl
from mojoui.csvio import read_table


def refused(path: String) -> String:
    try:
        _ = read_table(path, JobCtl())
        return ""
    except e:
        return String(e)


def main() raises:
    var path = String("build/s2/limit.csv")
    with open(path, "w") as f:
        f.write("a,b\n")
        for k in range(150_000):
            f.write(String(k) + ",0.5\n")
    _ = unsetenv("OMX_TABLE_MAX_BYTES")
    assert_equal(refused(path), "", "no limit")
    _ = setenv("OMX_TABLE_MAX_BYTES", "1000000")
    assert_true(refused(path).startswith("limit.csv is 2 MB: this server opens text tables up to"), refused(path))
    _ = setenv("OMX_TABLE_MAX_BYTES", String(1 << 30))
    assert_equal(refused(path), "", "under the limit")
    print("table limit: ok")
