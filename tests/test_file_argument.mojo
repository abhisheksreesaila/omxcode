# mojoui.files.file_argument: the file a window was started with (`omxplorer path/to/file.csv`, the launcher entry's %f)
# is the first command-line word after the program's name that ends in one of the app's suffixes and names a file;
# a Python host's own words (web.py, its build folder) and missing files are never it.
#   pixi run mojo run -I . tests/test_file_argument.mojo
from mojoui import libc
from mojoui.shared import environment
from std.testing import assert_equal
from std.os import makedirs
from mojoui.files import file_argument_in, local_path


def words(*ws: String) -> List[String]:
    var out = List[String]()
    for w in ws:
        out.append(String(w))
    return out^


def main() raises:
    var dir = "build/test-file-argument"
    makedirs(dir, exist_ok=True)
    var csv = dir + "/orders.csv"
    with open(csv, "w") as f:
        f.write("a,b\n1,2\n")
    var kinds = words(".csv", ".parquet", ".omx")
    assert_equal(file_argument_in(words("omxplorer", csv), kinds), csv, "the launcher's argument")
    assert_equal(file_argument_in(words("omxplorer"), kinds), "", "no argument: the Start screen")
    assert_equal(file_argument_in(words("omxplorer", dir + "/missing.csv"), kinds), "", "a missing file is not opened")
    assert_equal(file_argument_in(words("python", "mojoui/hosts/web.py", "build/omxplorer/web"), kinds), "", "the web host's words")
    assert_equal(file_argument_in(words("omxplorer", "--flag", csv), kinds), csv, "the first matching word")
    assert_equal(file_argument_in(words(csv), kinds), "", "the program's own name is never the file")
    var upper = dir + "/RUNS.CSV"
    with open(upper, "w") as f:
        f.write("a\n1\n")
    assert_equal(file_argument_in(words("omxplorer", upper), kinds), upper, "suffixes match in any case")
    # a launcher entry's %u hands a file as its address; a person pastes one from a file manager, or writes ~
    var odd = libc.realpath(dir) + "/été 100% (1).csv"
    with open(odd, "w") as f:
        f.write("a\n1\n")
    var address = "file://" + libc.realpath(dir) + "/%C3%A9t%c3%a9%20100%25%20(1).csv"
    assert_equal(local_path(address), odd)
    assert_equal(file_argument_in(words("omxplorer", address), kinds), odd, "a file:// address")
    assert_equal(local_path("file://localhost/a%20b"), "/a b")
    assert_equal(local_path("file:///a%20"), "/a ")
    assert_equal(local_path("~/a"), environment("HOME") + "/a")
    for same in ["file://other/a", "file:///a%2", "file:///a%zz", "file:///a%00b", "file:///a%ff", "file:///%C3", "file:///%c3%28", "file:///%ed%a0%80", "file:///%f5%80%80%80", "file:a", "/a%20b", "~a", "hf://a/b", ""]:
        assert_equal(local_path(String(same)), String(same))
    print("file_argument: ok")
