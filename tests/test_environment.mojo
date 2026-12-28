# mojoui.shared.environment: what it gives is a string a C call can take as it is, set or not (Mojo 1.1's getenv returns its
# default without a NUL at the end; a GTK field then showed the words that came next in memory, robotics round 1 S1).
from std.ffi import external_call, c_size_t
from std.os import setenv, unsetenv
from std.testing import assert_equal
from mojoui.shared import environment


def c_length(var c: String) -> Int:
    return Int(external_call["strlen", c_size_t](c.as_c_string_span()))


def main() raises:
    var name = "MOJOUI_TEST_ENVIRONMENT"
    _ = unsetenv(name)
    assert_equal(c_length(environment(name)), 0, "unset")
    assert_equal(environment(name, "a default"), "a default")
    assert_equal(c_length(environment(name, "a default")), 9, "unset, with a default")
    _ = setenv(name, "set")
    assert_equal(environment(name, "a default"), "set")
    assert_equal(c_length(environment(name)), 3, "set")
    var long = "http://omxplorer.example.internal:8080/a-longer-one"  # (past 23 bytes a String keeps its text on the heap)
    _ = setenv(name, long)
    assert_equal(environment(name), long)
    assert_equal(c_length(environment(name)), long.byte_length(), "a long one")
    _ = unsetenv(name)
    assert_equal(c_length(environment(name, long)), long.byte_length(), "unset, with a long default")
    _ = setenv(name, "")
    assert_equal(environment(name, "a default"), "", "set to nothing is set")
    assert_equal(c_length(environment(name, "a default")), 0, "set to nothing")
    print("environment: ok")
