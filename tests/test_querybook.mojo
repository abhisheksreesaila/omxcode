# mojoui.querybook unit test: saved query list, switching, error preserves last result, and view tags.
#   pixi run mojo run -I . tests/test_querybook.mojo
from std.testing import assert_equal, assert_true

from mojoui import View
from mojoui.view import Text
from mojoui.querybook import QueryBook, QB_SELECT, QB_NEW, QB_RUN, QB_PROMOTE, QB_SNAPSHOT


def find_tag(v: View, tag: String) -> Int:
    for i in range(len(v.nodes)):
        if v.nodes[i].name == tag:
            return i
    return -1


def main() raises:
    var qb = QueryBook()
    qb.ensure_default("fleet")
    assert_equal(len(qb.queries), 1)
    assert_equal(qb.current_name(), "Query 1")
    assert_true(qb.current_sql().find("fleet").or_else(-1) >= 0)

    # Record success, then error: previous result_table must survive!
    qb.record_success("Query 1", 467, 1.4, " on CPU")
    assert_equal(qb.queries[0].subtitle(), "467 rows · 1.4 ms on CPU")
    assert_equal(qb.current_result(), "Query 1")
    assert_equal(qb.queries[0].last_rows, 467)
    qb.record_error("no such column: foo")
    assert_equal(qb.current_result(), "Query 1")  # preserved!
    assert_true(qb.queries[0].subtitle().find("kept last").or_else(-1) >= 0)

    # Add second query and switch
    var q2 = qb.add("fleet")
    assert_equal(q2, 1)
    assert_equal(qb.current_name(), "Query 2")
    qb.select(0)
    assert_equal(qb.current_name(), "Query 1")

    var schema: List[String] = ["fleet: episode, lab, outcome", "telemetry: episode, t, pos_z"]
    var v = qb.view(schema, Text("result grid"), msg_base=8200)
    assert_equal(v.nodes[0].name, "querybook")
    assert_true(find_tag(v, "qb-new") > 0)
    assert_true(find_tag(v, "qb-item-0") > 0)
    assert_true(find_tag(v, "qb-item-1") > 0)
    assert_true(find_tag(v, "sql") > 0)
    assert_true(find_tag(v, "run-query") > 0)
    assert_true(find_tag(v, "qb-promote") > 0)
    assert_true(find_tag(v, "qb-snapshot") > 0)
    assert_true(find_tag(v, "query-said") > 0)
    assert_equal(v.nodes[find_tag(v, "run-query")].msg, 8200 + QB_RUN)
    print("querybook: ok")
