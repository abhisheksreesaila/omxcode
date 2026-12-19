# S-001 tests: mojoui.omxfile format 3 full investigation round-trip, format 2 compatibility,
# relative data_dir portability, path-traversal refusal, ref_only big-table save, inline query results,
# missing_refs handling, and inspect_omx_refs.
#   scripts/mxbuild.sh tests/test_omx_investigation.mojo -o build/test_omx_investigation && build/test_omx_investigation build/omx-inv

from std.testing import assert_equal, assert_true
from std.sys import argv
from std.memory import bitcast
from omxcore import Table, write_parquet, TEXT as MX_TEXT, DECIMAL as MX_DECIMAL, INT as MX_INT, FLOAT as MX_FLOAT, UNCOMPRESSED
from mojoui.sheet import Sheet
from mojoui.omxfile import (
    Investigation, SavedTableRef, SavedMediaRef, SavedDocRef, SavedTrackRef, SavedLink, SavedQueryItem,
    SavedCardObject, SavedCardTile, relativize_path, resolve_data_path, serialize_inline_table,
    deserialize_inline_table, save_omx, save_investigation, open_investigation, inspect_omx_refs, FORMAT, FORMAT_INV,
)
from mojoui.sheetpage import SheetObject, OBJ_CHART, OBJ_PIVOT, COMBINE_SUM, ORDER_TABLE
from mojoui.reportpage import ReportTile, ReportFilter, new_tile, TILE_SUM
from mojoui.json import Json
from mojoui.shared import make_dir


def make_sheet() raises -> Sheet:
    var t = Table.empty()
    var ep = t.add_column("episode", MX_TEXT)
    var amt = t.add_column("amount", MX_DECIMAL, 2)
    var cnt = t.add_column("count", MX_INT)
    for w in ["F00118", "F00119", "F00120"]:
        _ = t.add_word(ep, w)
    for k in range(3):
        t.append(ep, Int64(k))
        t.append(amt, Int64(1000 * (k + 1)))
        t.append(cnt, Int64(k + 5))
    return Sheet(t^.share(), False)


def make_query_sheet() raises -> Sheet:
    var t = Table.empty()
    var lab = t.add_column("lab", MX_TEXT)
    var rate = t.add_column("rate", MX_FLOAT)
    _ = t.add_word(lab, "AUTOLab")
    _ = t.add_word(lab, "TRI")
    t.append(lab, 0)
    t.append(rate, bitcast[DType.int64](Float64(0.425)))
    t.append(lab, 1)
    t.append_null(rate)
    return Sheet(t^.share(), False)


def main() raises:
    var args = argv()
    var folder = String(args[1]) if len(args) > 1 else String("build/omx-inv")
    var data_dir = folder + "/data"
    make_dir(folder)
    make_dir(data_dir)
    make_dir(data_dir + "/robot")

    # 1. Path relativization & traversal refusal
    assert_equal(relativize_path(data_dir + "/robot/F00118.mp4", data_dir), "robot/F00118.mp4")
    assert_equal(relativize_path("/etc/passwd", data_dir), "")
    assert_equal(relativize_path(data_dir + "/../secret.csv", data_dir), "")
    assert_equal(resolve_data_path("robot/F00118.mp4", data_dir), data_dir + "/robot/F00118.mp4")
    assert_equal(resolve_data_path("../etc/passwd", data_dir), "")
    assert_equal(resolve_data_path("robot/../../etc/passwd", data_dir), "")
    assert_equal(resolve_data_path("/etc/passwd", data_dir), "")
    assert_equal(resolve_data_path("robot\\bad.mp4", data_dir), "")
    # Filenames containing '..' inside a component are allowed
    assert_equal(resolve_data_path("robot/a..b.mp4", data_dir), data_dir + "/robot/a..b.mp4")

    # 2. Inline table round-trip (including FLOAT bits & nulls)
    var qsheet = make_query_sheet()
    var qjson = serialize_inline_table(qsheet)
    assert_true(qjson != "")
    var qj = Json.parse(qjson)
    var qback = deserialize_inline_table(qj, 0, False)
    assert_equal(qback.rows(), 2)
    assert_equal(qback.plain_text(0, 0), "AUTOLab")
    assert_equal(qback.plain_text(0, 1), "TRI")
    assert_true(not qback.is_null(1, 0))
    assert_true(qback.is_null(1, 1))
    assert_equal(qback.value(1, 0), bitcast[DType.int64](Float64(0.425)))

    # 3. Format-2 backward compatibility via open_investigation
    var s2 = make_sheet()
    var p2 = folder + "/legacy_v2.omx"
    save_omx(p2, s2)
    var inv2 = Investigation()
    var objs2 = List[SheetObject]()
    var tiles2 = List[ReportTile]()
    var filt2 = ReportFilter(-1, 0)
    var tabs2 = List[String]()
    var canvas2 = List[Int]()
    var back2 = open_investigation(p2, inv2, objs2, tiles2, filt2, tabs2, canvas2, data_dir, False)
    assert_equal(inv2.format_version, FORMAT)
    assert_equal(back2.rows(), 3)
    assert_equal(len(inv2.tables), 0)

    # 4. Format-3 full investigation round-trip
    var s3 = make_sheet()
    var inv = Investigation()
    inv.source_ref = "robot/fleet.parquet"
    inv.source_abs = data_dir + "/robot/fleet.parquet"
    inv.dest = 1
    inv.sidecar_mode = 1
    inv.sidecar_tab = 2
    inv.qb_active = 1
    inv.tables.append(SavedTableRef("grip_rates", "", "", "WITH x AS (SELECT * FROM fleet) SELECT * FROM x", "SQL result", 40, 420, 560, 300, qjson))
    inv.tables.append(SavedTableRef("telemetry", "robot/telemetry.parquet", "", "", "", 620, 420, 500, 300, ""))
    inv.media.append(SavedMediaRef("episode", "robot/F00118.mp4", "", 3, 40, 60, 520, 340, 12.73))
    inv.docs.append(SavedDocRef("notes", "robot/docs", "", 600, 60, 480, 600, 0, 2))
    inv.tracks.append(SavedTrackRef("track0", "robot/telemetry.parquet", "robot/F00118.mp4", 1, 40, 740, 720, 240))
    inv.links.append(SavedLink(2, "telemetry", "t", "", "episode", "t", "", 1.0, 0.5, 1.0, 0.0, 0))
    inv.queries.append(SavedQueryItem("All runs", "SELECT * FROM fleet", "all", ""))
    inv.queries.append(SavedQueryItem("Grip rates", "SELECT lab, rate FROM grip_rates", "rates", "grip_rates"))
    inv.card_objects.append(SavedCardObject("grip_rates", OBJ_CHART, 100, 100, 500, 320, "rate", "lab", "", 0, COMBINE_SUM, ORDER_TABLE, 10, 0))
    inv.card_tiles.append(SavedCardTile("grip_rates", TILE_SUM, "rate", "", COMBINE_SUM, ORDER_TABLE, 0, 0))

    var p3 = folder + "/full_v3.omx"
    save_investigation(p3, s3, inv, List[SheetObject](), List[ReportTile](), ReportFilter(-1, 0), ["Fleet", "Report"], [100, 20, 20, 700, 360, 1])

    # Inspect refs from footer alone
    var refs = inspect_omx_refs(p3)
    assert_equal(len(refs), 4)  # fleet.parquet, telemetry.parquet, F00118.mp4, docs

    # Reopen format 3
    var back_inv = Investigation()
    var back_objs = List[SheetObject]()
    var back_tiles = List[ReportTile]()
    var back_filt = ReportFilter(-1, 0)
    var back_tabs = List[String]()
    var back_canvas = List[Int]()
    var back3 = open_investigation(p3, back_inv, back_objs, back_tiles, back_filt, back_tabs, back_canvas, data_dir, False)
    assert_equal(back_inv.format_version, FORMAT_INV)
    assert_equal(back3.rows(), 3)
    assert_equal(back_inv.source_ref, "robot/fleet.parquet")
    assert_equal(back_inv.dest, 1)
    assert_equal(back_inv.sidecar_mode, 1)
    assert_equal(back_inv.sidecar_tab, 2)
    assert_equal(back_inv.qb_active, 1)
    assert_equal(len(back_inv.tables), 2)
    assert_equal(back_inv.tables[0].name, "grip_rates")
    assert_true(back_inv.tables[0].inline_json != "")
    var re_q = deserialize_inline_table(Json.parse(back_inv.tables[0].inline_json), 0, False)
    assert_equal(re_q.rows(), 2)
    assert_equal(re_q.plain_text(0, 0), "AUTOLab")
    assert_equal(len(back_inv.media), 1)
    assert_equal(back_inv.media[0].source_ref, "robot/F00118.mp4")
    assert_true(abs(back_inv.media[0].time - 12.73) < 0.001)
    assert_equal(len(back_inv.docs), 1)
    assert_equal(back_inv.docs[0].page, 2)
    assert_equal(len(back_inv.tracks), 1)
    assert_equal(back_inv.tracks[0].metric, 1)
    assert_equal(len(back_inv.links), 1)
    assert_true(abs(back_inv.links[0].offset - 0.5) < 0.001)
    assert_equal(len(back_inv.queries), 2)
    assert_equal(back_inv.queries[1].name, "Grip rates")
    assert_equal(len(back_inv.card_objects), 1)
    assert_equal(back_inv.card_objects[0].value_col, "rate")
    assert_equal(len(back_inv.card_tiles), 1)
    assert_equal(back_inv.card_tiles[0].source, "grip_rates")

    # 5. ref_only big-table save: resolves data_dir file on open, enforces allowlist, and records missing_refs when absent
    var raw_parquet = data_dir + "/robot/big_fleet.parquet"
    write_parquet(raw_parquet, s3.frame.bake(), "", UNCOMPRESSED)
    var ref_inv = Investigation()
    ref_inv.source_ref = "robot/big_fleet.parquet"
    ref_inv.ref_only = True
    var p_ref = folder + "/ref_only.omx"
    save_investigation(p_ref, s3, ref_inv)

    # Open with valid data_dir → loads all 3 rows from big_fleet.parquet
    var got_inv = Investigation()
    var got_s = open_investigation(p_ref, got_inv, back_objs, back_tiles, back_filt, back_tabs, back_canvas, data_dir, False)
    assert_equal(got_s.rows(), 3)
    assert_equal(len(got_inv.missing_refs), 0)

    # Open with per-share allowlist that omits big_fleet.parquet → denied cleanly (0 rows, recorded in missing_refs)
    var deny_inv = Investigation()
    var allow_other: List[String] = [p_ref]
    var deny_s = open_investigation(p_ref, deny_inv, back_objs, back_tiles, back_filt, back_tabs, back_canvas, data_dir, False, False, True, allow_other)
    assert_equal(deny_s.rows(), 0)
    assert_equal(len(deny_inv.missing_refs), 1)

    # Open against an empty data_dir → does not crash, reports missing_refs
    var empty_dir = folder + "/empty_data"
    make_dir(empty_dir)
    var miss_inv = Investigation()
    var miss_s = open_investigation(p_ref, miss_inv, back_objs, back_tiles, back_filt, back_tabs, back_canvas, empty_dir, False)
    assert_equal(miss_s.rows(), 0)
    assert_equal(len(miss_inv.missing_refs), 1)
    assert_equal(miss_inv.missing_refs[0], "robot/big_fleet.parquet")

    # 6. Malformed unequal-length inline table is refused
    var bad_inl = False
    try:
        _ = deserialize_inline_table(Json.parse('{"cols":[{"n":"a","k":0,"s":0},{"n":"b","k":0,"s":0}],"data":[[1,2],[3]]}'), 0, False)
    except:
        bad_inl = True
    assert_true(bad_inl, "unequal inline columns must raise")

    # 7. Empty string vs null in TEXT inline column
    var t_emp = Table.empty()
    var tc = t_emp.add_column("note", MX_TEXT)
    _ = t_emp.add_word(tc, "")
    _ = t_emp.add_word(tc, "hi")
    t_emp.append(tc, 0)
    t_emp.append_null(tc)
    t_emp.append(tc, 1)
    var emp_s = Sheet(t_emp^.share(), False)
    var emp_back = deserialize_inline_table(Json.parse(serialize_inline_table(emp_s)), 0, False)
    assert_equal(emp_back.rows(), 3)
    assert_true(not emp_back.is_null(0, 0))
    assert_equal(emp_back.plain_text(0, 0), "")
    assert_true(emp_back.is_null(0, 1))
    assert_equal(emp_back.plain_text(0, 2), "hi")

    # 8. Future format > 3 refused with clear message
    var p_future = folder + "/future.omx"
    write_parquet(p_future, s3.frame.bake(), '{"omx": 99}', UNCOMPRESSED)
    var raised = False
    try:
        _ = open_investigation(p_future, miss_inv, back_objs, back_tiles, back_filt, back_tabs, back_canvas, data_dir, False)
    except e:
        raised = True
        assert_true("newer" in String(e), String(e))
    assert_true(raised)

    print("ALL OMX INVESTIGATION TESTS PASSED")
