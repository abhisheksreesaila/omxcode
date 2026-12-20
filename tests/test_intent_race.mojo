# App Intents' in-process runs under load (goal 101 review, D-8959): omx_intent_run used to rewrite the runner table on the
# caller's thread (omxIntentsRegister) while earlier runs' Tasks read it: a Swift Dictionary read and written at once. Now the
# table is written once under the inbox's lock and each run captures its runner before its Task starts. Here: 400 runs started
# back to back, interleaved with intents_listen (which also registered), plus unknown kinds; every stream must end with its
# answer (FINAL "isn't ready" for a real kind while the app doesn't listen, ERROR for an unknown one) and Swift must hold
# nothing afterwards. Linux: says why and passes.
#   scripts/mac-swift-test tests/test_intent_race.mojo "intents data/Intents.swift" -- examples/pnote/Intents.swift
from std.testing import assert_equal, assert_true
from std.sys import CompilationTarget
from mojoui.swiftbridge import swift_why, swift_call, swift_live, swift_pump, SwiftStream, EV_FINAL, EV_ERROR
from mojoui.appleintents import intent_run, intents_why
from mojoui.clock import now_ns
from mojoui import libc


def main() raises:
    comptime if not CompilationTarget.is_macos():
        print("intent race: macOS only (" + swift_why() + "): ok")
        return
    var why = intents_why()
    if why != "":
        print("intent race: BLOCKED " + why)
        return
    var runs = List[SwiftStream]()
    var unknown = List[Bool]()
    for i in range(400):
        if i % 7 == 0:
            _ = swift_call("omx_intents_listen", 0)  # (registered the runners again before D-8959)
        var bad = i % 11 == 0
        runs.append(intent_run("no_such_intent" if bad else "search_notes", '{"query":"x' + String(i) + '"}'))
        unknown.append(bad)
    var finals = 0
    var errors = 0
    var wrong = 0
    var t0 = now_ns()
    var done = 0
    while done < len(runs) and Float64(now_ns() - t0) / 1e9 < 60:
        done = 0
        for k in range(len(runs)):
            if runs[k].ended:
                done += 1
                continue
            for e in runs[k].poll():
                if e.kind == EV_FINAL:
                    finals += 1
                    if unknown[k] or "isn't ready" not in e.text:
                        wrong += 1
                elif e.kind == EV_ERROR:
                    errors += 1
                    if not unknown[k] or "no intent" not in e.text:
                        wrong += 1
        _ = swift_pump(2)
    for k in range(len(runs)):
        runs[k].free()
    var n_unknown = 0
    for u in unknown:
        if u:
            n_unknown += 1
    print("intent race: " + String(len(runs)) + " runs, " + String(finals) + " answers, " + String(errors) + " unknown-kind errors, " + String(wrong) + " wrong, " + String(swift_live()) + " streams left")
    assert_equal(done, len(runs), "every run ended")
    assert_equal(finals, len(runs) - n_unknown)
    assert_equal(errors, n_unknown)
    assert_equal(wrong, 0)
    assert_equal(swift_live(), 0)
    print("intent race: ok")
