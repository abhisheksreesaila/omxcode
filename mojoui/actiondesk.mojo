# mojoui.actiondesk (goal 101): where an app takes the calls of its actions (mojoui.actions) from every transport at once, and
# where each answer goes back to the one that asked. The registry stays transport-free; this desk knows the transports:
#   T_INBOX   mojoui.actions' inbox: the hosts' own ways in (the Mac's Services menu, Dock menu, a Spotlight result, Handoff),
#             a test's `act:` step; answers kept for action_reply
#   T_INTENT  App Intents (Siri, Shortcuts, Spotlight's actions) through the Swift bridge's inbox (mojoui.appleintents)
#   (next goal: T_MCP, the MCP server; a CLI)
#
#   in update() on App.jobs_message:
#       var reg = self.actions()
#       for c in take_calls(reg):
#           answer(c, self.perform(c))
# A call that doesn't fit its action's schema is answered with why at once and never reaches the app.

from mojoui.actions import Actions, ActionCall, ActionResult, take_actions, keep_reply
from mojoui.appleintents import intents_next, intent_reply
from std.os import getenv

comptime T_INBOX = 0
comptime T_INTENT = 1


def _log(line: String):
    if getenv("MOJOUI_TEST", "") != "" or getenv("MOJOUI_ACTION_LOG", "") != "":
        print("ACTION: " + line, flush=True)


def take_calls(actions: Actions) -> List[ActionCall]:
    """Every waiting call from every transport, checked against `actions` (oldest first per transport)."""
    var out = List[ActionCall]()
    for c in take_actions():
        try:
            out.append(actions.call(c.name, c.args, c.source, c.id, T_INBOX))
        except e:
            var r = ActionResult.failed(String(e))
            keep_reply(c.id, r)
            _log(c.source + " " + c.name + " refused: " + r.wire())
    for q in intents_next():
        try:
            out.append(actions.call(q.kind, q.text, "Shortcuts", q.id, T_INTENT))
        except e:
            _ = intent_reply(q.id, String(e))
            _log("Shortcuts " + q.kind + " refused: " + String(e))
    return out^


def answer(call: ActionCall, result: ActionResult):
    """The app's answer to `call`, sent back the way the call came."""
    if call.transport == T_INTENT:
        _ = intent_reply(call.id, result.text)
    else:
        keep_reply(call.id, result)
    _log(call.source + " " + call.name + " " + call.args + " -> " + result.wire())
