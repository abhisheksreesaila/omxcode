# Where a question in SQL ran, as the engine's answer tells it (mojoui.cardsql.place_of; D-12642): the device it gives is the
# last step's, its notes name the others. And without a copy on the card nothing is asked of it, whatever the question is.
#   scripts/mxbuild.sh tests/test_cardsql.mojo -o build/test_cardsql && CUDA_VISIBLE_DEVICES="" build/test_cardsql
from std.testing import assert_equal, assert_true
from omxcore import Catalog, Table, PlannerOptions, INT, FLOAT, TIMESTAMP
from mojoui.cardsql import ask_sql, place_of, place_words, ON_CPU, ON_CARD, ON_BOTH, ON_NEITHER
from mojoui.tablejobs import worth_a_copy


struct Said(Copyable, Movable):
    """What the engine says of an answer, and the place that means."""

    var on_gpu: Bool
    var notes: List[String]
    var place: Int

    def __init__(out self, on_gpu: Bool, var notes: List[String], place: Int):
        self.on_gpu = on_gpu
        self.notes = notes^
        self.place = place


def main() raises:
    var bad = 0
    var cases: List[Said] = [
        Said(True, ["device: GPU, a copy of runs is there"], ON_CARD),
        Said(False, ["device: CPU, 2,000 rows"], ON_CPU),
        Said(False, List[String](), ON_CPU),
        Said(True, List[String](), ON_CARD),
        Said(False, ["device: CPU, 5,000 rows; 1 earlier step ran on the GPU", "step: e: 5,000 rows"], ON_BOTH),
        Said(True, ["device: GPU, a copy of runs is there", "step: b: 5,000 rows"], ON_BOTH),  # (a median inside it: the CPU's)
        Said(True, ["device: GPU, a copy of runs is there; 1 earlier step ran on the GPU", "step: b: 5,000 rows"], ON_CARD),
        Said(True, ["device: GPU, a copy of runs is there; 1 earlier step ran on the GPU", "step: b: 5,000 rows", "step: c: 10 rows"], ON_BOTH),
        Said(True, ["device: GPU, a copy of runs is there", "step: b: merged into the question, nothing materialized"], ON_CARD),
        Said(True, ["device: GPU, a copy of runs is there", "window: RANK over 24 rows"], ON_BOTH),
        Said(True, ["asof_join: 200,000 / 200,000 left rows matched in 1.2 ms (GPU)"], ON_BOTH),
        Said(False, ["step: b: 5,000 rows", "window: RANK over 24 rows"], ON_CPU),
    ]
    for c in cases:
        var got = place_of(c.on_gpu, c.notes)
        if got != c.place:
            print("WRONG", ", ".join(c.notes), "->" + place_words(got, "the card") + ", not" + place_words(c.place, "the card"))
            bad += 1

    # asked of the CPU by name when no copy is there: a question's own plan says so
    var t = Table.empty()
    var at = t.add_column("at", TIMESTAMP)
    var n = t.add_column("n", INT)
    for i in range(100_000):
        t.append(at, Int64(1_767_000_000_000_000_000) + Int64(i) * 1_000_000)
        t.append(n, Int64(i % 7))
    var log = t^.share()
    var catalog = Catalog()
    catalog.add_table("log", log)
    var a = ask_sql(catalog, "SELECT COUNT(*) AS c, SUM(b.n) AS s FROM log a ASOF JOIN log b ON a.at >= b.at", PlannerOptions())
    assert_equal(a.place, ON_CPU)
    assert_equal(a^.take_table().get(0, 0), 100_000)
    assert_equal(ask_sql(catalog, "EXPLAIN SELECT COUNT(*) AS c FROM log", PlannerOptions()).place, ON_NEITHER)

    # which inserted tables get a copy on the card: not one that is mostly doubles
    assert_true(worth_a_copy(log))
    var joints = Table.empty()
    _ = joints.add_column("at", TIMESTAMP)
    for j in range(6):
        _ = joints.add_column("joint " + String(j), FLOAT)
    assert_true(not worth_a_copy(joints^.share()))
    assert_equal(bad, 0)
    print("cardsql: ok")
