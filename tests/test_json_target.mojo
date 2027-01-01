# The vendored JSON reader builds for the processor every package is for (scripts/target.sh: x86-64-v3) and reads right there:
# it took AVX2 to mean that carry-less multiply is there too, which that target doesn't promise, and the compiler then died on any
# program that calls json.loads (D-12631). Strings with escapes and quotes across 64-byte blocks: what that instruction is used for.
#   scripts/mxbuild.sh tests/test_json_target.mojo -o build/test_json_target && build/test_json_target
from std.testing import assert_equal
from json import loads


def main() raises:
    for before in range(70):
        var text = '{"k":"' + String("a") * before + '\\\\\\"{}[],: é\\n","n":[1,2,' + String(before) + "]}"
        var v = loads(text)
        assert_equal(v["k"].string_value(), String("a") * before + '\\"{}[],: é\n')
        assert_equal(Int(v["n"][2].int_value()), before)
    print("json target: ok")
