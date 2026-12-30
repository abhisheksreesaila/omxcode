# mojoui.procstat (goal 79's race): this process's age and resident memory, for hosts' timing and memory steps
# (firstscreen:, rss:), and any process's memory (mojoui.tableroom). Linux reads /proc; other systems answer -1 until they get theirs.


def proc_age_ms() -> Float64:
    """How long this process has been running (ms): /proc/uptime less /proc/self/stat's start time (clock ticks)."""
    try:
        var up = String(open("/proc/uptime", "r").read())
        var stat = String(open("/proc/self/stat", "r").read())
        var close = stat.rfind(")").or_else(-1)
        var fields = String(stat[byte=close + 2:]).split(" ")
        var start_ticks = Float64(Int(String(fields[19])))
        var uptime = Float64(String(up.split(" ")[0]))
        return (uptime - start_ticks / 100.0) * 1000.0
    except:
        return -1.0


def status_kb(field: String, pid: Int = 0) -> Int:
    """A line of a process's /proc status in KB (VmRSS: the memory it holds; VmHWM: the most so far), this one's without a
    `pid`; -1 where there's none. (statm counts in pages, which aren't 4 KB on every machine.)"""
    try:
        var text: String
        with open("/proc/" + (String(pid) if pid > 0 else String("self")) + "/status", "r") as f:
            text = f.read()
        for line in text.split("\n"):
            if String(line).startswith(field + ":"):
                return Int(String(String(line).split()[1]))
    except:
        pass
    return -1


def rss_mb() -> Float64:
    var kb = status_kb("VmRSS")
    return Float64(kb) / 1024.0 if kb >= 0 else -1.0
