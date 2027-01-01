# "Install MAX" (goal 108, the Mac): MAX is Modular's, so omxconsole doesn't carry it; it fetches it from Modular's own
# channel, when the person asks, into a folder of its own (MXC_HOME/max). Nothing else on the machine changes. The
# package manager is pixi: the one on PATH, else a pinned release, its checksum checked, kept beside MAX.
# Three packages, because `max` alone can't serve: max-serve has `max serve`, max-contrib has Qwen3 and Gemma 3.

from std.os import getenv, makedirs
from std.os.path import exists
from std.sys import CompilationTarget
from mojoui.process import Process, file_tail
from mojoui.json import json_string
from learn import read_text

comptime MAX_VERSION = "26.8.0"  # (the one everything here was tested with)
comptime PIXI = "0.87.0"
comptime PIXI_MAC_SHA = "7883851c1e442d13745b3a1c83c18a760869e55519e6e85177c359faf48d29f1"
comptime PIXI_LINUX_SHA = "8b101f60fcd7a3792e5788f92477f9e5d77ab7aa57f30ab25e244fbf7bac6aa7"
comptime TERMS = "https://www.modular.com/legal/max-license"

comptime SCRIPT = """set -eu
cd "$OMX_MAX_DIR"
rm -f ready
if [ "$(uname)" = Darwin ] && ! xcrun --find metal > /dev/null 2>&1; then
  if [ -d "$(xcode-select -p 2> /dev/null)/Platforms/MacOSX.platform" ]; then
    echo "Xcode is here, but not its Metal part. In Terminal: xcodebuild -downloadComponent MetalToolchain . Then press Try again." >&2; exit 3
  fi
  echo "MAX needs Apple's Xcode to use this Mac's graphics chip. Install Xcode from the App Store (it is free), open it once, then press Try again." >&2
  exit 3
fi
pixi="$(command -v pixi || true)"
if [ -z "$pixi" ]; then
  echo "Downloading pixi, the installer MAX uses"
  curl -fsSL --retry 2 -o pixi.tar.gz "https://github.com/prefix-dev/pixi/releases/download/v$OMX_PIXI/$OMX_PIXI_FILE"
  if command -v sha256sum > /dev/null; then got="$(sha256sum pixi.tar.gz)"; else got="$(shasum -a 256 pixi.tar.gz)"; fi
  [ "${got%% *}" = "$OMX_PIXI_SHA" ] || { rm -f pixi.tar.gz; echo "The installer that arrived isn't the one expected, so it wasn't run. Try again." >&2; exit 4; }
  tar -xzf pixi.tar.gz pixi; rm -f pixi.tar.gz; chmod +x pixi; pixi="$PWD/pixi"
fi
echo "Downloading MAX $OMX_MAX_VERSION from Modular"
"$pixi" install --manifest-path "$PWD/pixi.toml"
echo "Checking it starts"
.pixi/envs/default/bin/max --version
echo "$OMX_MAX_VERSION" > ready
"""


def max_dir(home: String) -> String:
    return home + "/max"


def own_max(home: String) -> String:
    """The `max` this console installed ("" when it hasn't, didn't finish, or an older console put an older one there)."""
    var path = max_dir(home) + "/.pixi/envs/default/bin/max"
    return path if String(read_text(max_dir(home) + "/ready").strip()) == MAX_VERSION and exists(path) else String("")


def manifest(platform: String) -> String:
    return ('[workspace]\nname = "omxconsole-max"\nchannels = ["https://conda.modular.com/max", "conda-forge"]\nplatforms = ["' + platform
            + '"]\n\n[dependencies]\npython = "3.13.*"\nmax = "==' + MAX_VERSION + '"\nmax-serve = "==' + MAX_VERSION + '"\nmax-contrib = "==' + MAX_VERSION + '"\n')


def last_line(text: String) -> String:
    var out = String("")
    for line in text.split("\n"):
        var l = String(String(line).strip())
        if l != "":
            out = l^
    return out^


struct MaxInstall(Movable):
    """At most one install at a time."""
    var child: List[Process]
    var problem: String  # why the last one failed ("" when none did)
    var home: String

    def __init__(out self, home: String):
        self.child = List[Process]()
        self.problem = ""
        self.home = home

    def log(self) -> String:
        return max_dir(self.home) + "/install.log"

    def running(self) -> Bool:
        return len(self.child) > 0

    def start(mut self) raises:
        """Begins it, unless one is going. Ends in `done()`."""
        if self.running():
            return
        var dir = max_dir(self.home)
        makedirs(dir, exist_ok=True)
        var mac = CompilationTarget.is_macos()
        with open(dir + "/pixi.toml", "w") as f:
            f.write(manifest("osx-arm64" if mac else "linux-64"))
        self.problem = ""
        with open(self.log(), "w") as f:  # (a retry's first step, or its reason, isn't the last try's)
            f.write("")
        # (this process's own pixi and conda variables would point the install at another project)
        var env: List[String] = ["OMX_MAX_DIR=" + dir, "OMX_MAX_VERSION=" + String(MAX_VERSION), "OMX_PIXI=" + String(PIXI),
                                 "OMX_PIXI_FILE=" + ("pixi-aarch64-apple-darwin.tar.gz" if mac else "pixi-x86_64-unknown-linux-musl.tar.gz"),
                                 "OMX_PIXI_SHA=" + String(PIXI_MAC_SHA if mac else PIXI_LINUX_SHA), "MXC_ADMIN_KEY=", "MXC_API_KEY=",
                                 "CONDA_PREFIX=", "CONDA_DEFAULT_ENV=", "CONDA_SHLVL=", "PIXI_PROJECT_ROOT=", "PIXI_PROJECT_MANIFEST=",
                                 "PIXI_ENVIRONMENT_NAME=", "PIXI_IN_SHELL=", "PIXI_PROJECT_NAME="]
        self.child.append(Process.start(["/bin/sh", "-c", String(SCRIPT)], self.log(), env))

    def done(mut self) -> Bool:
        """Every tick: True once, when an install has just ended well. A failed one leaves its reason in `problem`."""
        if not self.running() or self.child[0].running():
            return False
        var code = self.child[0].exit_code()
        _ = self.child.pop(0)
        if code == 0 and own_max(self.home) != "":
            return True
        var why = last_line(file_tail(self.log(), 2000))
        self.problem = why if why != "" else "The install stopped (" + String(code) + ")."
        return False

    def stop(mut self):
        if self.running():
            _ = self.child[0].stop(2_000)
            _ = self.child.pop(0)

    def json(self) -> String:
        """The `max` object's install fields."""
        var step = last_line(file_tail(self.log(), 2000)) if self.running() else String("")
        return ('"installing": ' + ("true" if self.running() else "false") + ', "step": ' + json_string(step) + ', "problem": ' + json_string(self.problem)
                + ', "installs": ' + json_string(MAX_VERSION) + ', "terms": ' + json_string(TERMS))
