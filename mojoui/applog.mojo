# mojoui.applog: an app's own log line that a physical phone's console shows too (goal 88). `print` reaches a terminal,
# the web server's log, the Simulator's --stdout file and Android's logcat, but on a physical iPhone an app's standard
# output goes nowhere: only the unified log (NSLog, os_log) reaches the console that `idevicesyslog` and Console.app read.
#
#   from mojoui.applog import log
#   log("TRIPS: ready days=3")        # printed (flushed) everywhere; on macOS and iOS also NSLog'd
#
# NSLog is variadic; it is called with the whole line as its format and no further arguments (no `%` survives: each is
# doubled), so arm64 Apple's rule that variadic arguments go on the stack never comes into play. Looked up with dlsym
# (Foundation is already loaded by every Apple host), so nothing new is linked; a build without Foundation just prints.

from std.memory import Pointer
from mojoui.libc import _darwin, _sym


def log(text: String):
    print(text, flush=True)
    if not _darwin():
        return
    var f = _sym("NSLog")
    if f == 0:
        return
    var ns = _ns_string(text.replace("%", "%%"))
    if ns == 0:
        return
    Pointer(to=f).unsafe_bitcast[def(Int) thin abi("C") -> None]()[](ns)


def _ns_string(text: String) -> Int:
    """An autoreleased NSString (objc_msgSend through dlsym: this file builds into every target, Linux included)."""
    var get_class = _sym("objc_getClass")
    var get_sel = _sym("sel_registerName")
    var send = _sym("objc_msgSend")
    if get_class == 0 or get_sel == 0 or send == 0:
        return 0
    var name = String("NSString")
    var c = Pointer(to=get_class).unsafe_bitcast[def(Int) thin abi("C") -> Int]()[](Int(name.as_c_string_span().unsafe_ptr()))
    var sel_text = String("stringWithUTF8String:")
    var s = Pointer(to=get_sel).unsafe_bitcast[def(Int) thin abi("C") -> Int]()[](Int(sel_text.as_c_string_span().unsafe_ptr()))
    var t = text
    var ns = Pointer(to=send).unsafe_bitcast[def(Int, Int, Int) thin abi("C") -> Int]()[](c, s, Int(t.as_c_string_span().unsafe_ptr()))
    _ = name
    _ = sel_text
    _ = t  # (keep-alive: their bytes were read by address)
    return ns
