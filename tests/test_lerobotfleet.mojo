# mojoui.lerobotfleet (robotics round 2, L1): a LeRobot v3 dataset's episodes as a table, from meta/episodes alone; what the
# story asks of it, answered by the engine. The numbers are printed for tests/test_lerobotfleet.py, which reads the same files with pyarrow.
#   scripts/mxbuild.sh tests/test_lerobotfleet.mojo -o build/l1/test_lerobotfleet && build/l1/test_lerobotfleet read DATASET OUT
#   (or: test_lerobotfleet names)
from std.sys import argv
from std.testing import assert_equal, assert_true
from omxcore import Catalog, sql
from mojoui.clock import now_ns
from mojoui.charts import fixed
from mojoui.lerobotfleet import read_lerobot, is_lerobot, lerobot_out, says_any, gripper_features, Feature, EPISODES_FILE
from mojoui.csvio import read_table
from mojoui.starter import Starter


def names() raises:
    var f: List[Feature] = [Feature("action.gripper_position", "float32", 1), Feature("observation.gripper_position", "float32", 1),
                            Feature("observation.gripper_position_both", "float32", 2), Feature("gripper_position_name", "string", 1)]
    assert_equal(gripper_features(f), ["observation.gripper_position", "action.gripper_position"])
    assert_equal(says_any("task", ["put"]), "(' ' || replace(replace(replace(lower(task), ',', ' '), '.', ' '), '|', ' ') || ' ' LIKE '% put %')")
    assert_true(not is_lerobot("/nowhere"))
    print("lerobot names: ok")


def read(folder: String, dest: String) raises:
    assert_true(is_lerobot(folder))
    var t0 = now_ns()
    var f = read_lerobot(folder)
    var t1 = now_ns()
    f.write(dest)
    var t2 = now_ns()
    var s = Starter.read(dest)
    var imp = read_table(s.path(EPISODES_FILE))
    var t3 = now_ns()
    print("EPISODES " + String(imp.rows))
    print("MS read=" + fixed(Float64(t1 - t0) / 1e6, 1) + " write=" + fixed(Float64(t2 - t1) / 1e6, 1) + " open=" + fixed(Float64(t3 - t2) / 1e6, 1))
    print("SUCCESS " + f.success)
    print("GRIPPER " + f.gripper + " tiny=" + String(f.tiny))
    print("CAMERAS " + ",".join(f.cameras))
    print("SKIPPED " + String(len(f.skipped)))
    for k in f.skipped:
        print("  " + k.name + " [" + k.type + "] " + k.reason)
    var cat = Catalog()
    cat.add_table("episodes", imp.table)
    for q in s.questions:
        var a0 = now_ns()
        var answer = sql(cat, q.sql)
        var a = answer.take_table()
        var ids = String("")
        for r in range(a.rows()):
            if q.name != "success_by_task":
                ids += (" " if r > 0 else "") + String(Int(a.get(0, r)))
        print("ANSWER " + q.name + " " + String(a.rows()) + " rows " + fixed(Float64(now_ns() - a0) / 1e6, 1) + " ms: " + ids)


def main() raises:
    if String(argv()[1]) == "names":
        names()
    else:
        read(String(argv()[2]), String(argv()[3]))
