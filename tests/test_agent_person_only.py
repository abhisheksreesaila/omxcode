"""What only a person may say yes to is no agent's tool (View.person_only: goal 68's Allow, S1's Publish): not a dialog so
tagged, nothing in it, not a menu item; and the web host's agent link refuses them by number too (GTK's: tests/test_publish.py).

    pixi run python tests/test_agent_person_only.py      # prints "agent_person_only: ok"
"""
import os
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path[:0] = [str(ROOT / "mojoui" / "hosts"), str(ROOT / "tests")]
import agent  # noqa: E402
import web  # noqa: E402
from test_agent_secret import node, serve  # noqa: E402

MODULE = ROOT / "build/omxplorer/web"
DIALOG, ITEM, MENU, MENUBAR = agent.DIALOG, agent.ITEM, agent.MENU, agent.MENUBAR


class FakeHost:
    nodes = [node(agent.VSTACK, children=[1, 4, 9]),
             node(MENUBAR, children=[2]),
             node(MENU, text="File", children=[3, 8]),
             node(ITEM, name="person-only-publish", text="Publish to server…", msg=5),
             dict(node(DIALOG, name="person-only-publish-dialog", text="Publish to server", children=[5]), msg2=6),
             node(agent.VSTACK, children=[6, 7]),
             node(agent.FIELD, name="publish-server", hint="Server", msg=7),
             node(agent.BUTTON, name="publish-check", text="Check", msg=8),
             node(ITEM, text="Save", msg=9),
             node(agent.BUTTON, text="Undo", msg=10)]

    def handle(self, op):
        return {"ok": True, "title": "fake", "design": "omxqua", "nodes": self.nodes, "widgets": [], "busy": False} if op["op"] == "view" else {"ok": True}


def main():
    path = Path(tempfile.mkdtemp()) / "link.sock"
    srv = serve(FakeHost(), path)
    host = agent.Host(attach=path)
    names = [a.name for a in host.actions]
    assert names == ["file-save", "undo"], names
    screen = host.call("screen", {})
    assert 'Dialog "Publish to server" (only the person at the screen can use it)' in screen and "publish-check" not in screen, screen
    assert web.person_only(FakeHost.nodes) == {3, 4, 5, 6, 7}
    srv.shutdown()
    if MODULE.joinpath("mojoui_app.so").exists():
        in_the_app()
    print("agent_person_only: ok")


def in_the_app():
    """omxplorer in the agent's own session, a sheet open and the dialog on the screen (opened as a person's click would)."""
    os.environ.update(OMX_CONFIG=tempfile.mkdtemp(), OMX_DOCUMENTS=tempfile.mkdtemp(), OMX_STARTER="", CUDA_VISIBLE_DEVICES="")
    os.environ.pop("MOJOUI_PY_HOSTED", None)  # (importing web.py set it: a hosted app has no Publish at all)
    app = agent.Host(MODULE)
    for step in ("new-blank-sheet", "file-new-blank-sheet", "blank-sheet", "create"):
        if app.action(step):
            app.call(step, {})
    assert app.action("file-save"), [a.name for a in app.actions]
    item = next(i for i, n in enumerate(app.nodes) if n["text"].startswith("Publish to server"))
    app.mod.event(app.handle, item, 0, "", 0)
    app.reload()
    assert any(n["kind"] == DIALOG and n["text"] == "Publish to server" for n in app.nodes), "the dialog isn't on the screen"
    assert {"publish-server", "publish-key", "publish-check"} <= {n["name"] for n in app.nodes}
    names = [t["name"] for t in app.tools()]
    assert not [n for n in names if "publish" in n or n == "close-dialog"], names
    print("agent_person_only: omxplorer's own dialog: ok |", len(names), "tools, none of them publish's")


main()
