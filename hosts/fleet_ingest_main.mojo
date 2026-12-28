# The omxplorer Server's bag reader (robotics round 1, S2): one bag read with mojoui.fleet in a process of its own, so a
# bag that crashes the reader ends only this process. mojoui/hosts/bagwatch.py runs it for each new or changed bag under
# a watched folder. It writes only into OUT; the bags are only read. CPU only.
#   scripts/mxbuild.sh hosts/fleet_ingest_main.mojo -o build/omxplorer/web/fleet_ingest
#   fleet_ingest read FOLDER BAG OUT    # BAG (one of FOLDER's) → OUT/runs.csv, moments.csv, stops.csv, story.json, bag.json
#   fleet_ingest story FOLDER OUT       # OUT/story.json for the runs in OUT/runs.csv (many bags' tables put together)
#   fleet_ingest whole FOLDER OUT       # every bag of FOLDER in one read (what the parts put together must equal: the test)
# bag.json: {"splits_read", "bytes", "duration_s", "messages_read", "cameras", "skipped_topics": [{"topic", "reason"}], "error"}
# Exit: 0 read; 1 not read (bag.json's error says why); 2 usage.
from std.os import makedirs
from mojoui.csvio import read_table
from mojoui.fleet import Fleet, Run, read_bags, read_fleet
from mojoui.json import json_string
from mojoui.shared import arguments, exit_with
from mojoui.sheet import Sheet


def skipped_json(note: String) -> String:
    """Run.note ("not read: /a (protobuf), /b (cbor)") as a list of {"topic", "reason"}."""
    var out = String("[")
    var said = String("not read: ")
    if note.startswith(said):
        for part in String(note[byte = said.byte_length() :]).split(", "):
            var p = String(part)
            var at = p.rfind(" (")
            if at < 0:
                continue
            out += ("," if out != "[" else "") + "{\"topic\": " + json_string(String(p[byte=:at])) + ", \"reason\": " + json_string(String(p[byte = at + 2 : p.byte_length() - 1])) + "}"
    return out + "]"


def read_one(folder: String, bag: String, dest: String) raises -> Bool:
    makedirs(dest, exist_ok=True)
    var f = read_bags(folder, [bag])
    var s = String("{")
    if len(f.runs) > 0:
        f.write(dest)
        ref r = f.runs[0]
        s += "\"splits_read\": 1"
        s += ", \"duration_s\": " + String(Float64(r.end_ns - r.start_ns) / 1e9)
        s += ", \"messages_read\": " + String(r.messages)
        s += ", \"cameras\": " + String(len(r.cameras))
        s += ", \"skipped_topics\": " + skipped_json(r.note) + ", "
    var why = String(f.problems[0].removeprefix(bag + ": ")) if len(f.problems) > 0 else String("")
    s += "\"error\": " + json_string(why) + "}"
    with open(dest + "/bag.json", "w") as o:
        o.write(s + "\n")
    return len(f.runs) > 0


def write_story(folder: String, dest: String) raises:
    var f = Fleet(folder)
    var runs = Sheet(read_table(dest + "/runs.csv", whole=True).table, False)
    var name = runs.index("run")
    var cams = runs.index("cameras")
    for k in range(runs.rows()):
        var r = Run(runs.plain_text(name, k), "")
        if runs.plain_text(cams, k) not in ("", "0"):
            r.cameras.append("camera")  # (story() asks only whether it has one)
        f.runs.append(r^)
    with open(dest + "/story.json", "w") as o:
        o.write(f.story())


def main():
    var args = arguments()
    try:
        if len(args) == 5 and args[1] == "read":
            if not read_one(args[2], args[3], args[4]):
                exit_with(1)
        elif len(args) == 4 and args[1] == "story":
            write_story(args[2], args[3])
        elif len(args) == 4 and args[1] == "whole":
            read_fleet(args[2]).write(args[3])
        else:
            print("usage: fleet_ingest read FOLDER BAG OUT | fleet_ingest story FOLDER OUT | fleet_ingest whole FOLDER OUT")
            exit_with(2)
    except e:
        print("fleet_ingest: " + String(e))
        exit_with(1)
