# M4 native FFI & shared-table behavioral tests:
# 1. mojoui.shared _Global fast path matches MOJOUI_SHARED_<pid> env table and atomic slot/count ops.
# 2. build_surface_index(look) matches Look.surface(role) (first-match semantics) across all 534 omxqua surfaces,
#    duplicate roles, missing roles, and liquid/counter themes.
#   pixi run mojo run -I . -I vendor tests/test_m4_native_ffi.mojo
from std.testing import assert_true, assert_false, assert_equal
from std.sys import is_defined
from mojoui.shared import ensure_shared, get_shared, put_shared, cas_shared, count_at, count_add, count_of, environment
from mojoui import libc
from mojoui.theme import Look, Surface, build_surface_index
from mojoui.clock import now_ns
from themes.omxqua import omxqua, omxqua_counter
from themes.liquid import liquid


def _dummy_sf(role: String, w: Int) -> Surface:
    var s = Surface(role, 0, -1, -1, -1, -1, -1, -1, -1, -1, [], 0, 0, 0, -1, "", 0, 0, 0, 0, 0, 0, 0, False)
    s.width = w
    return s^


def test_shared_fast_path() raises:
    ensure_shared()
    var env_val = environment("MOJOUI_SHARED_" + String(libc.getpid()))
    assert_true(env_val != "", "MOJOUI_SHARED_<pid> must still be published in environ")
    var env_addr = Int(env_val)
    assert_true(env_addr != 0)
    # Verify the active table (whether _Global or stack-buffer getenv) is the exact MOJOUI_SHARED_<pid> table
    assert_equal(count_at(0) - 8 * 512, env_addr, "active shared table must match MOJOUI_SHARED_<pid>")

    # Use app-range test slots 84..86
    put_shared(84, 0)
    assert_equal(get_shared(84), 0)
    assert_true(cas_shared(84, 0, 987654))
    assert_false(cas_shared(84, 0, 111111))
    assert_equal(get_shared(84), 987654)
    put_shared(84, 0)

    var before = count_of(85)
    var prev = count_add(85, 7)
    assert_equal(prev, before)
    assert_equal(count_of(85), before + 7)

    # Exercise repeated lookups on both _Global and -D MXFRAME_SERIAL (stack-buffer getenv) paths
    var iters = 10_000 if is_defined["MXFRAME_SERIAL"]() else 100_000
    var t0 = now_ns()
    var acc = 0
    for _ in range(iters):
        acc += get_shared(84)
    var ms = (now_ns() - t0) // 1_000_000
    assert_equal(acc, 0)
    assert_equal(count_at(0) - 8 * 512, env_addr, "repeated lookups must keep exact same table address")
    print("  shared fast path: OK (" + String(iters) + " get_shared = " + String(ms) + " ms, serial=" + String(is_defined["MXFRAME_SERIAL"]()) + ")")


def test_surface_index_parity() raises:
    # Duplicate roles must return the FIRST index, matching Look.surface()
    var custom = Look.none()
    custom.surfaces.append(_dummy_sf("dup", 100))
    custom.surfaces.append(_dummy_sf("only", 200))
    custom.surfaces.append(_dummy_sf("dup", 300))
    var cidx = build_surface_index(custom)
    assert_equal(cidx.get("dup", -1), custom.surface("dup"))
    assert_equal(cidx.get("dup", -1), 0)
    assert_equal(cidx.get("only", -1), custom.surface("only"))
    assert_equal(cidx.get("only", -1), 1)
    assert_equal(cidx.get("missing", -1), -1)

    # Exact parity across all surfaces of omxqua (534), omxqua_counter, and liquid
    for t in [omxqua(False), omxqua(True), omxqua_counter(False), liquid(False), liquid(True)]:
        var idx = build_surface_index(t.look)
        for k in range(len(t.look.surfaces)):
            ref role = t.look.surfaces[k].role
            assert_equal(idx.get(role, -1), t.look.surface(role))
        assert_equal(idx.get("no-such-role-xyz", -1), -1)

    # Speed comparison on omxqua's 534 surfaces: Dict lookup vs linear Look.surface()
    var th = omxqua(False)
    var idx = build_surface_index(th.look)
    var probes: List[String] = ["card", "table-dense-cell", "stage-avatar", "no-such-role", "swatch-5"]
    var N = 2000
    var sink = 0
    var t0 = now_ns()
    for _ in range(N):
        for ref r in probes:
            sink += th.look.surface(r)
    var lin_ns = Float64(now_ns() - t0) / Float64(N * len(probes))

    t0 = now_ns()
    for _ in range(N):
        for ref r in probes:
            sink += idx.get(r, -1)
    var dict_ns = Float64(now_ns() - t0) / Float64(N * len(probes))
    assert_true(sink != 0, "unexpected sink 0")
    print("  surface_index parity: OK (linear=", lin_ns, "ns vs dict=", dict_ns, "ns, sink=", sink, ")")


def main() raises:
    test_shared_fast_path()
    test_surface_index_parity()
    print("test_m4_native_ffi: OK")
