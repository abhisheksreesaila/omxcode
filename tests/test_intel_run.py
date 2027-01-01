"""scripts/intel_run.py runs a package on every Intel processor it can reach, a real one and an imitated one, says which, and fails
when there is neither: a package nobody ran isn't a package that ran. The app itself is left out here.
  pixi run python tests/test_intel_run.py"""
import contextlib
import io
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
import intel_run  # noqa: E402


def ran(real, qemu, server=False, answers=None):
    """(what it ran on, what it printed, how it ended) on a machine with this processor and this qemu."""
    on = []
    intel_run.real_intel = lambda: real
    intel_run.shutil.which = lambda name: "/usr/bin/" + name if qemu else None
    intel_run.window = lambda folder, cpu, name, tmp: on.append(cpu) or "its window opens"
    intel_run.letters = lambda folder, cpu, tmp: on.append("letters " + cpu) or "letters"
    intel_run.answers = lambda folder, cpu, tmp: on.append("server " + cpu) or (answers or {}).get(cpu, [("/v1", 200, "x"), ("/admin", 200, "y"), ("omxc", 0, "z")])
    out, end = io.StringIO(), None
    with tempfile.TemporaryDirectory() as d, contextlib.redirect_stdout(out):
        if server:
            (Path(d) / "consoled").touch()
        sys.argv = ["intel_run.py", d, "omxconsole" if server else "omxplorer"]
        try:
            intel_run.main()
        except SystemExit as e:
            end = str(e)
    return on, out.getvalue(), end


INTEL, AMD, HERE = intel_run.INTEL, intel_run.AMD, intel_run.HERE
on, said, end = ran("Xeon", True)
assert on == [HERE, "letters " + HERE, INTEL, "letters " + INTEL] and end is None, (on, end)
assert "ok (Xeon)" in said and f"ok ({INTEL}, imitated)" in said, said
on, said, end = ran("", True)
assert on == [INTEL, "letters " + INTEL] and end is None and "imitated only" in said, (on, said, end)
on, said, end = ran("Xeon", False)
assert on == [HERE, "letters " + HERE] and end is None and "on this processor only" in said, (on, said, end)
on, said, end = ran("", False)
assert on == [] and "NOT RUN" in end and "ok" not in said, (on, said, end)
on, said, end = ran("Xeon", True, server=True)
assert on == ["server " + HERE, "server " + AMD, HERE, "server " + INTEL, INTEL] and end is None, (on, end)
on, said, end = ran("Xeon", True, server=True, answers={INTEL: [("/v1", 200, "other"), ("/admin", 200, "y"), ("omxc", 0, "z")]})
assert "differ" in end, end
print("intel run: ok")
