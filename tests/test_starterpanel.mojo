# mojoui.starterpanel, TableCards.follow_time & TableWork.ask(extra_paths):
# Option B guided story rail (desktop + phone wrap), callout, data-driven SQL conclusion (5,000 & 63,344 runs) & playhead sync.
#   scripts/mxbuild.sh tests/test_starterpanel.mojo -o build/test_starterpanel && build/test_starterpanel
from std.time import sleep
from std.testing import assert_equal, assert_true, assert_false
from omxcore import Table, INT as MX_INT, DECIMAL as MX_DECIMAL, TEXT as MX_TEXT
from mojoui.app import Event
from mojoui.shared import make_dir
from mojoui.csvio import read_table
from mojoui.sheet import Sheet
from mojoui.text import Font
from mojoui.theme import Palette
from mojoui.tablecard import TableCards
from mojoui.tablejobs import TableWork
from mojoui.links import Links, Selection, parse_link
from mojoui.starter import Starter, share_starter
from mojoui.starterpanel import (StarterPanel, ConclusionStats, know_starter_tables, rail_height, STORY_RAIL_H, STORY_RAIL_PHONE_H,
                                 SP_START, SP_TOGGLE, SP_NEXT, SP_BACK, SP_SKIP, SP_RESTART, SP_SQL_TOGGLE,
                                 SP_EXPLORE, SP_STEP_BASE, SP_RUN_BASE, SP_ACT_START, SP_ACT_TOGGLE,
                                 SP_ACT_STEP, SP_ACT_SKIP, SP_ACT_RESTART, SP_ACT_EXPLORE, SP_ACT_SQL, SP_ACT_QUESTION)
from mojoui.view import View, BUTTON, PROMINENT


def write(path: String, text: String) raises:
    with open(path, "w") as f:
        f.write(text)


def tag_index(v: View, tag: String) -> Int:
    for i in range(len(v.nodes)):
        if v.nodes[i].name == tag:
            return i
    return -1


def count_prominent(v: View) -> Int:
    var n = 0
    for i in range(len(v.nodes)):
        if v.nodes[i].kind == BUTTON and v.nodes[i].style == PROMINENT:
            n += 1
    return n


def build_fleet_sheet(rows: Int, failures: Int, grip_losses: Int, speed_over: Int, max_spd_centi: Int) raises -> Sheet:
    """Builds an in-memory fleet Sheet of `rows` rows (fast even at 63,344 rows)."""
    var t = Table.empty()
    var c_ep = t.add_column("episode", MX_TEXT)
    _ = t.add_word(c_ep, "F00118")
    _ = t.add_word(c_ep, "F99999")
    var c_succ = t.add_column("success", MX_INT)
    var c_mg = t.add_column("missed_grasp", MX_INT)
    var c_rg = t.add_column("regrasps", MX_INT)
    var c_spd = t.add_column("peak_speed", MX_DECIMAL, 2)
    for i in range(rows):
        t.append(c_ep, Int64(0 if i == 0 else 1))
        var succ = 0 if i < failures else 1
        t.append(c_succ, Int64(succ))
        t.append(c_mg, Int64(1 if (succ == 0 and i < grip_losses // 2) else 0))
        t.append(c_rg, Int64(1 if (succ == 0 and (grip_losses // 2) <= i < grip_losses) else 0))
        var spd = max_spd_centi if i == 0 else (235 if i < speed_over else 112)
        t.append(c_spd, Int64(spd))
    return Sheet(t^.share(), False)


def main() raises:
    var dir = String("build/test-starterpanel")
    make_dir(dir)

    # 1. TableCards.follow_time: 244-row 15 Hz slice selects 0-based row 191 (displayed 192) at 12.73s, O(log N), non-reentrant, edit-safe
    var tcsv = String("t,gripper,gripper_event,pos_z,speed\n")
    for r in range(244):
        var t = Float64(r) / 15.0
        var g = "0.96476" if r == 191 else ("0.07048" if r == 203 else "0.97357")
        var ev = "open" if r == 203 else ""
        tcsv += String(t) + "," + g + "," + ev + ",0.62854,0.20908\n"
    write(dir + "/telemetry.csv", tcsv)
    var imp = read_table(dir + "/telemetry.csv")
    var font = Font()
    var pal = Palette.plain_dark()
    var tables = TableCards(4100, 230)
    var k = tables.add("episode_telemetry", Sheet(imp.table, False), 0, 0, 560, 420, font, pal)
    var links = Links(7600)
    _ = links.add(parse_link("episode_telemetry.t ~ episode.t +0"))
    var moved = tables.follow_time(links.follow(Selection.at_time("episode", 12.73)))
    assert_equal(moved, 1)
    assert_equal(tables.cards[k].grid.cur_row, 191)  # 0-based 191 = displayed row 192
    assert_equal(tables.selected, -1)  # non-reentrant
    assert_equal(tables.follow_time(links.follow(Selection.at_time("episode", 12.732))), 0)

    # Active edit guard: playhead tick never clobbers an in-progress cell edit
    tables.cards[k].grid.editing = True
    assert_equal(tables.follow_time(links.follow(Selection.at_time("episode", 5.33333))), 0)
    assert_equal(tables.cards[k].grid.cur_row, 191)
    tables.cards[k].grid.editing = False

    # Non-zero offset (+2.0s): video at 7.333s -> telemetry 5.333s -> row 80; video at 14.73s -> row 191
    var olinks = Links(7600)
    _ = olinks.add(parse_link("episode_telemetry.t ~ episode.t +2.0"))
    assert_equal(tables.follow_time(olinks.follow(Selection.at_time("episode", 7.33333))), 1)
    assert_equal(tables.cards[k].grid.cur_row, 80)
    assert_equal(tables.follow_time(olinks.follow(Selection.at_time("episode", 14.73))), 1)
    assert_equal(tables.cards[k].grid.cur_row, 191)

    # Non-monotonic column fallback (> 64 rows, gripper dips at 191 & 203): falls back to linear scan accurately
    var glinks = Links(7600)
    _ = glinks.add(parse_link("episode_telemetry.gripper ~ episode.t +0"))
    assert_equal(tables.follow_time(glinks.follow(Selection.at_time("episode", 0.07))), 1)
    assert_equal(tables.cards[k].grid.cur_row, 203)
    # Re-querying monotonic column `t` still hits binary search accurately
    assert_equal(tables.follow_time(links.follow(Selection.at_time("episode", 12.7333))), 1)
    assert_equal(tables.cards[k].grid.cur_row, 191)
    print("table-follow-time: ok")

    # 2. Starter story.json with data-driven conclusion + TableWork.ask(extra_paths)
    var fleet5k = build_fleet_sheet(5000, 1240, 970, 0, 189)
    fleet5k.write_csv(dir + "/fleet.csv")
    write(dir + "/story.json",
          '{"title": "Why did the robot drop it?", "start": "Start tour", "lead": "5,000 runs", "credit": "DROID CC-BY-4.0", '
          + '"sheet": "fleet.csv", "tables": ["telemetry.csv"], "hero": "F00118", '
          + '"public_note": "CPU sample · {rows} runs", '
          + '"download_url": "https://omxlabs.tech/#download", "download_label": "Download GPU app (all 63,344 runs)", '
          + '"questions": [{"name": "episode_telemetry", "question": "F00118 telemetry", "sql": "SELECT t, gripper FROM telemetry WHERE gripper > 0.9"}, '
          + '{"name": "grip_failures", "question": "Grip failures", "sql": "SELECT episode FROM fleet WHERE success = 0 AND (missed_grasp > 0 OR regrasps > 0)"}], '
          + '"steps": ['
          + '{"label": "Import fleet", "headline": "5,000 robot runs", "body": "F00118 failed.", "cta": "Join video & telemetry →", "focus": ["table"]}, '
          + '{"label": "Join video & sheet", "headline": "Video + 244 rows", "body": "Joined on episode.", "cta": "Freeze drop at 12.73s →", "question": "episode_telemetry", "links": ["episode_telemetry.t ~ episode.t +0"], "focus": ["video", "episode_telemetry"]}, '
          + '{"label": "Drop at 12.73s", "headline": "Row 192: gripper opens", "body": "Gripper 0.965 at z=0.629m.", "cta": "Check all failures →", "seek": 12.73, "focus": ["video", "episode_telemetry"]}, '
          + '{"label": "Fleet conclusion", "headline": "Fleet pattern", "body": "Live fleet query.", "cta": "Explore freely", "question": "grip_failures", "focus": ["conclusion", "grip_failures"]}], '
          + '"conclusion": {'
          + '"sql": "SELECT SUM(CASE WHEN success = 0 THEN 1 ELSE 0 END), SUM(CASE WHEN success = 0 AND (missed_grasp > 0 OR regrasps > 0) THEN 1 ELSE 0 END), SUM(CASE WHEN peak_speed > 2.175 THEN 1 ELSE 0 END), MAX(peak_speed) FROM fleet", '
          + '"headline": "{c1} of {c0} failed runs ({pct}%) show grip loss — {c2} exceed the 2.175 rad/s joint speed limit.", '
          + '"kpi1_label": "failed runs with missed grasp or regrasp (incl. {hero})", '
          + '"kpi2_title": "{c2} runs (peak {c3} rad/s)", '
          + '"kpi2_label": "exceeding Franka 2.175 rad/s joint velocity limit", '
          + '"kpi3_public": "hosted CPU sample · native Linux app runs all 63,344 runs on GPU", '
          + '"kpi3_native": "queried live across fleet & 15 Hz telemetry", '
          + '"body": "Across {rows} runs, {c1} of {c0} failures ({pct}%) had grip loss while {c2} runs exceeded 2.175 rad/s (peak {c3} rad/s)."}}')
    assert_equal(share_starter(dir), 2)
    var starter = Starter.read(dir)

    # Prove TableWork.ask(extra_paths) queries shared telemetry off the UI thread without telemetry being on TableCards
    var empty_cards = TableCards(4100, 230)
    var work = TableWork()
    assert_true(work.ask(empty_cards, "SELECT t, gripper FROM telemetry", "fleet", fleet5k, "episode_telemetry", pal, starter.table_paths()))
    var spins = 0
    while work.running_query() and spins < 400:
        sleep(0.005)
        spins += 1
    var ans = work.take_answer()
    assert_true(Bool(ans), "TableWork.ask with extra_paths produced an Answer")
    assert_equal(ans.value().card.sheet.rows(), 244)
    print("extra-paths-query: ok")

    # Prove know_starter_tables registers shared starter tables when absent, and skips when the page or a TableCard
    # already carries that SQL name (so a user's own telemetry.csv keeps its schema and links, F-004 review).
    var starter_links = Links()
    _ = starter_links.know("fleet", ["episode", "outcome"])
    know_starter_tables(starter, starter_links, True, "fleet", empty_cards)
    _ = starter_links.add(parse_link("telemetry.t = fleet.episode"))
    assert_equal(len(starter_links), 1, "shared starter telemetry registered when absent from page and board")
    var bogus_raised = False
    try:
        _ = starter_links.add(parse_link("telemetry.nope = fleet.episode"))
    except:
        bogus_raised = True
    assert_true(bogus_raised, "know_starter_tables registered telemetry columns so unknown column raises")

    var page_links = Links()
    _ = page_links.know("fleet", ["episode", "outcome"])
    _ = page_links.know("Telemetry", ["run_id", "voltage"])  # file_stem("Telemetry.csv") -> sql_name "telemetry"
    _ = page_links.add(parse_link("telemetry.run_id = fleet.episode"))
    assert_equal(len(page_links), 1)
    know_starter_tables(starter, page_links, True, "Telemetry", empty_cards)
    assert_equal(len(page_links), 1, "user's own Telemetry.csv page keeps its schema and link")
    page_links.check(parse_link("telemetry.run_id = fleet.episode"))

    write(dir + "/user_telemetry.csv", "run_id,voltage\nF00118,12.0\n")
    var user_imp = read_table(dir + "/user_telemetry.csv")
    var user_cards = TableCards(4200, 230)
    _ = user_cards.add("Telemetry", Sheet(user_imp.table, False), 0, 0, 400, 300, font, pal)
    var card_links = Links()
    _ = card_links.know("fleet", ["episode", "outcome"])
    _ = card_links.know("Telemetry", ["run_id", "voltage"])
    _ = card_links.add(parse_link("telemetry.run_id = fleet.episode"))
    know_starter_tables(starter, card_links, True, "fleet", user_cards)
    assert_equal(len(card_links), 1, "user's own Telemetry.csv TableCard keeps its schema and link")
    print("know-starter-tables-collision: ok")

    # 3. Live ConclusionStats & rendered conclusion_view text on BOTH 5,000-run sample AND 63,344-run desktop scale
    var stats5k = ConclusionStats.compute("fleet", fleet5k, starter.conclusion, starter.table_paths())
    assert_equal(stats5k.total_rows, 5000)
    assert_equal(stats5k.c0, 1240)
    assert_equal(stats5k.c1, 970)
    assert_equal(stats5k.pct, 78)
    assert_equal(stats5k.c2, 0)
    assert_equal(stats5k.c3, "1.89")
    assert_equal(stats5k.extra_rows, 244)

    var fleet63k = build_fleet_sheet(63344, 15836, 12194, 3, 241)
    var stats63k = ConclusionStats.compute("fleet", fleet63k, starter.conclusion, starter.table_paths())
    assert_equal(stats63k.total_rows, 63344)
    assert_equal(stats63k.c0, 15836)
    assert_equal(stats63k.c1, 12194)
    assert_equal(stats63k.pct, 77)
    assert_equal(stats63k.c2, 3)
    assert_equal(stats63k.c3, "2.41")

    var panel = StarterPanel(7800)

    # Start card & Inspector panel debt pieces + their actions
    var sc = panel.start_card(starter)
    assert_true(tag_index(sc, "starter") >= 0 and tag_index(sc, "story-start") >= 0)
    assert_equal(panel.update(Event(7800 + SP_START, "", 0), starter), SP_ACT_START)
    assert_equal(panel.update(Event(7800 + SP_TOGGLE, "", 0), starter), SP_ACT_TOGGLE)
    assert_true(panel.inspector_open)
    var ip = panel.inspector_panel(starter)
    assert_true(tag_index(ip[0], "questions") >= 0 and tag_index(ip[0], "run-question-1") >= 0)
    assert_equal(panel.update(Event(7800 + SP_RUN_BASE + 1, "", 0), starter), SP_ACT_QUESTION)
    assert_equal(panel.asked_question, 1)

    # Option B desktop + phone rail & step tour
    panel.begin_tour(starter)
    assert_true(panel.tour_active and not panel.inspector_open)
    assert_equal(rail_height(1440), STORY_RAIL_H)
    assert_equal(rail_height(390), STORY_RAIL_PHONE_H)
    var rail_desk = panel.rail_view(starter, public=True, sample_rows=5000, win_w=1440)
    var rail_phone = panel.rail_view(starter, public=True, sample_rows=5000, win_w=390)
    assert_equal(rail_desk.nodes[tag_index(rail_desk, "sample-pill")].text, "CPU sample · 5,000 runs")
    assert_equal(rail_phone.nodes[tag_index(rail_phone, "sample-pill")].text, "CPU sample · 5,000 runs")
    assert_equal(rail_phone.nodes[tag_index(rail_phone, "tour-step-1")].text, "1")  # compact pill on 390px phone
    assert_equal(count_prominent(rail_desk), 0)
    assert_equal(count_prominent(rail_phone), 0)

    var c1 = panel.callout_view(starter)
    assert_equal(tag_index(c1, "tour-back"), -1)
    assert_equal(count_prominent(c1), 1)
    assert_equal(panel.update(Event(7800 + SP_NEXT, "", 0), starter), SP_ACT_STEP)
    assert_equal(panel.tour_step, 1)
    assert_equal(panel.update(Event(7800 + SP_SQL_TOGGLE, "", 0), starter), SP_ACT_SQL)
    assert_true(tag_index(panel.callout_view(starter), "tour-sql") >= 0)

    assert_equal(panel.update(Event(7800 + SP_STEP_BASE + 3, "", 0), starter), SP_ACT_STEP)
    assert_equal(panel.tour_step, 3)

    # Verify actual rendered text on Step 4 Conclusion Card for BOTH 5k web & 63,344 native
    var conc5k = panel.conclusion_view(starter, stats5k, public=True)
    assert_equal(
        conc5k.nodes[tag_index(conc5k, "conclusion-headline")].text,
        "970 of 1,240 failed runs (78%) show grip loss — 0 exceed the 2.175 rad/s joint speed limit.",
    )
    assert_equal(conc5k.nodes[tag_index(conc5k, "conclusion-kpi1")].text, "970 / 1,240 (78%)")
    assert_equal(conc5k.nodes[tag_index(conc5k, "conclusion-kpi2")].text, "0 runs (peak 1.89 rad/s)")
    assert_equal(conc5k.nodes[tag_index(conc5k, "conclusion-kpi3")].text, "5,000 rows · 244 linked rows")
    assert_equal(count_prominent(conc5k), 1)
    assert_true(tag_index(conc5k, "tour-download") >= 0)

    var conc63k = panel.conclusion_view(starter, stats63k, public=False)
    assert_equal(
        conc63k.nodes[tag_index(conc63k, "conclusion-headline")].text,
        "12,194 of 15,836 failed runs (77%) show grip loss — 3 exceed the 2.175 rad/s joint speed limit.",
    )
    assert_equal(conc63k.nodes[tag_index(conc63k, "conclusion-kpi2")].text, "3 runs (peak 2.41 rad/s)")
    assert_true(conc63k.nodes[tag_index(conc63k, "conclusion-body")].text.find("while 3 runs exceeded 2.175 rad/s") >= 0)
    assert_equal(tag_index(conc63k, "tour-download"), -1)  # native desktop copy hides download button
    assert_equal(count_prominent(conc63k), 1)

    assert_equal(panel.update(Event(7800 + SP_BACK, "", 0), starter), SP_ACT_STEP)
    assert_equal(panel.tour_step, 2)
    assert_equal(panel.update(Event(7800 + SP_EXPLORE, "", 0), starter), SP_ACT_EXPLORE)
    assert_false(panel.tour_active)
    assert_equal(panel.update(Event(7800 + SP_RESTART, "", 0), starter), SP_ACT_RESTART)
    assert_true(panel.tour_active and panel.tour_step == 0)
    assert_equal(panel.update(Event(7800 + SP_SKIP, "", 0), starter), SP_ACT_SKIP)
    assert_false(panel.tour_active)
    print("conclusion-stats-5k-and-63k: ok")
    print("starterpanel: ok")
