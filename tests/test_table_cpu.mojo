# mojoui.gpu's Table where there is no graphics card (or it isn't asked for): made, summed on the CPU, thrown away, many
# times. Mojo 1.3 destroyed two of its fields before they had a value (a crash in AsyncRT_DeviceBuffer_release): E1,
# scripts/init_loops.py. Prints "table cpu: ok".
#   CUDA_VISIBLE_DEVICES= pixi run mojo run -I . tests/test_table_cpu.mojo
from std.testing import assert_equal, assert_true
from mojoui.gpu import Table, Row, Filter


def by_first(r: Row, f: Filter) -> Int:
    return Int(r[0])


def second(r: Row, f: Filter) -> Int:
    return Int(r[1])


def main() raises:
    for use_gpu in [True, False]:
        for size in [1000, 0, 7]:
            var cols = List[List[Int32]]()
            for c in range(8):
                cols.append([Int32(i % 4 if c == 0 else i) for i in range(size)])
            var t = Table(cols, use_gpu)
            assert_equal(t.count, size)
            assert_true(use_gpu or not t.on_gpu(), "a card nobody asked for")
            var got = t.group_sum[by_first, second](4, Filter(0), use_gpu=False)
            var want = 0
            for i in range(0, size, 4):
                want += i
            assert_equal(got.sums[0], want)
            assert_equal(got.counts[1], (size + 2) // 4)
    print("table cpu: ok")
