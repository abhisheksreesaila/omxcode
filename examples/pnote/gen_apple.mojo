# Writes Personal Note's App Intents (Intents.swift) and Info.plist lines (Info.extra.plist) from its action registry
# (pnactions.mojo, goal 101) into the folder given: scripts/gen_apple.sh pnote copies them here, or with --check fails when
# the committed ones differ.
from std.sys import argv
from pnactions import pnote_actions
from mojoui.appleintents import intents_swift, services_plist


def main() raises:
    var out = String(argv()[1]) if len(argv()) > 1 else String(".")
    var a = pnote_actions()
    var cmd = "scripts/gen_apple.sh pnote"
    with open(out + "/Intents.swift", "w") as f:
        f.write(intents_swift(a, cmd))
    with open(out + "/Info.extra.plist", "w") as f:
        f.write("<!-- GENERATED from Personal Note's action registry (examples/pnote/pnactions.mojo) by " + cmd + ": don't edit; one key per line (scripts/build.sh plist_extra) -->\n" + services_plist(a))
    print("gen_apple: " + String(len(a.list)) + " actions → " + out)
