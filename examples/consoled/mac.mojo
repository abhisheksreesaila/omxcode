# What a Mac says about itself (goal 108, the Mac): Linux keeps these in /proc and nvidia-smi, a Mac answers through a few
# small programs every Mac has. Each answer is parsed by a function of its own, so the tests run on Linux too.

from std.os import getenv, setenv
from std.sys import CompilationTarget
from mojoui.process import output

comptime GPU_SHARE_PERMILLE = 740  # (of a Mac's memory, what Metal lets one program use for graphics: 12.71 of 17.18 GB on an M4, measured)


def parse_vm_stat(text: String) -> Int:
    """`vm_stat`'s memory nobody holds on to, in bytes: free, speculative, inactive and purgeable pages (-1: not its answer)."""
    var page = 0
    var pages = 0
    var seen = False
    for raw in text.split("\n"):
        var line = String(raw)
        try:
            if line.startswith("Mach Virtual Memory Statistics"):
                var at = line.find("page size of ").or_else(-1)
                if at >= 0:
                    page = Int(atol(String(String(line[byte = at + 13 :]).split(" ")[0])))
            for name in ["Pages free:", "Pages speculative:", "Pages inactive:"]:
                if line.startswith(name):
                    pages += Int(atol(String(String(line[byte = String(name).byte_length() :]).strip(" ."))))
                    seen = True
        except:
            return -1
    return page * pages if page > 0 and seen else -1


def graphics_mb(memory: Int) -> Int:
    """What graphics can use of a Mac's memory, in MB."""
    return memory // 1000 * GPU_SHARE_PERMILLE // (1024 * 1024)


def mac_memory() -> Tuple[String, Int, Int]:
    """(the chip's name, graphics MB in all, MB of it in use) on an Apple Silicon Mac; ("", 0, 0) anywhere else."""
    if not CompilationTarget.is_macos():
        return ("", 0, 0)
    var lines = output(["/usr/sbin/sysctl", "-n", "machdep.cpu.brand_string", "hw.memsize"], 3000).split("\n")
    if len(lines) < 2 or not String(lines[0]).startswith("Apple"):
        return ("", 0, 0)
    try:
        var total = graphics_mb(Int(atol(String(String(lines[1]).strip()))))
        var free = parse_vm_stat(output(["/usr/bin/vm_stat"], 3000)) // (1024 * 1024)
        return (String(String(lines[0]).strip()), total, max(0, total - free) if free >= 0 else 0)
    except:
        return ("", 0, 0)


def mac_ps(field: String, pid: Int) -> String:
    """One `ps` field of a process ("" when it's gone, or a zombie)."""
    var text = String(output(["/bin/ps", "-o", "stat=,"+ field + "=", "-p", String(pid)], 3000).strip())
    if text == "" or text.startswith("Z"):
        return ""
    var at = text.find(" ").or_else(-1)
    return String(String(text[byte = at + 1 :]).strip()) if at >= 0 else String("")


def mac_name() -> String:
    """The name this Mac answers to on the network, without .local ("" when it can't be told)."""
    return String(output(["/usr/sbin/scutil", "--get", "LocalHostName"], 3000).strip())


def longer_path(path: String, home: String, mac: Bool) -> String:
    """PATH and, after it, the folders people's tools are installed in. An app opened from the Finder or a launcher gets
    the system's short PATH, not the terminal's, so `max`, `caddy` and `jupyter` wouldn't be found."""
    var out = path if path != "" else String("/usr/bin:/bin:/usr/sbin:/sbin")
    var more: List[String] = [home + "/.pixi/bin", home + "/.local/bin", home + "/.modular/bin"]
    if mac:
        more += ["/opt/homebrew/bin", "/usr/local/bin"]
    for dir in more:
        if (":" + out + ":").find(":" + dir + ":").or_else(-1) < 0:
            out += ":" + dir
    return out


def find_tools():
    """Once, at the start and before any thread: this process's PATH, and so its children's, made longer_path."""
    _ = setenv("PATH", longer_path(getenv("PATH"), getenv("HOME"), CompilationTarget.is_macos()), True)
