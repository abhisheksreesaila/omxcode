# The model page (model-page.js): one page per model at #/models/<name>/<tab>. A header with the tabs and the model's
# verbs; below it the tab. Overview is here: Right now (four tiles), Tokens (the last 5 minutes), About, GPU fit, Call it.

from mojoui.view import View, Text, Button, Icon, VStack, HStack, Spacer, Divider, Canvas, SUBTLE, PLAIN, ICON_ONLY, CENTER, START, END
from mojoui.chip import Chip, Badge
from mojoui.codeblock import CodeBlock
from mojoui.sparkline import SparklineView
from mojoui.header import PillTabs, TabHeader, ActionGroup
from mojoui.buttons import FlatButton
from mojoui.panel import Panel, PanelTitle, PanelRow, PanelGrid, StatTile, StatGrid, Fact, FactText, FactLink, FactList, KEYS_WIDE, KEYS_COMPACT
from mojoui.marks import StatusMark, GOOD, QUIET
from mojoui.copy import CopyRow, LabeledValue, CodePanel
from mojoui.meter import UsageBar
from mojoui.chip import TagEditor
from mojoui.fields import OutlinedField
from api import chat_curl
from data import Store, Model, row_of, hardware, strip_arch
from msgs import PLACE, TAB, CMD_STOP, CMD_RESTART, CMD_COPY, CMD_REMOVE, CMD_START, COPY_CURL, REMOVE_LABEL, ADD_LABEL, NEW_LABEL_TEXT, NEW_LABEL_ENTER, KEYS, SPARK, FIT
from mojoui.numformat import rounded, round1, en_number, duration_short

comptime TAB_KEYS: List[String] = ["overview", "chat", "benchmark", "logs", "notebook"]
comptime TAB_TITLES: List[String] = ["Overview", "Chat", "Benchmark", "Logs", "Notebook"]
comptime TAB_ICONS: List[String] = ["box", "comment", "gauge", "scroll-text", "book-open"]
comptime TAB_HUES: List[Int] = [2, 1, 5, 0, 2]  # model-page.js MODEL_TABS: --hue-network (data-2), --hue-bench (data-5), --hue-logs (ink-2), --hue-notebook (data-2)


def tab_index(tab: String) -> Int:
    var keys = materialize[TAB_KEYS]()
    for k in range(len(keys)):
        if keys[k] == tab:
            return k
    return 0


@fieldwise_init
struct Fit(Copyable, Movable):
    """model-page.js fitView: this model's GPU memory against the others and the card."""
    var present: Bool
    var total_gb: Float64
    var this_gb: Float64
    var others_gb: Float64
    var free_gb: Float64


def fit_of(st: Store, name: String) -> Fit:
    var hw = hardware(st)
    var mine = 0.0
    var others = 0.0
    var used, total = hw.used_gb, hw.total_gb
    for c in st.crew:
        if c[0] == name:
            mine = round1(c[1])
            if c[3] > 0:
                used, total = round1(c[2]), round1(c[3])  # (its own card, when there are two)
        else:
            others += round1(c[1])
    if mine > 0:
        others = max(0.0, used - mine)  # (every other program on the card too: the three add up to the card)
    return Fit(hw.present, total, mine, round1(others), round1(total - used))


def model_header(m: Model, tab: String, phone: Bool) -> View:
    """The tabs and the verbs for the model's state (commandsFor): one filled verb, the power one; Remove last."""
    var cmds: List[View] = []
    if m.state == "ready":
        cmds.append(FlatButton("Stop", CMD_STOP, "square", filled=True, compact=phone))
        cmds.append(FlatButton("Restart", CMD_RESTART, "rotate-cw", hue=8, compact=phone))  # (commandsFor: restart in --oq-warn)
    elif m.state == "starting":
        cmds.append(FlatButton("Stop", CMD_STOP, "square", filled=True, compact=phone))
    elif m.state == "crashed":
        cmds.append(FlatButton("Restart", CMD_RESTART, "rotate-cw", filled=True, compact=phone))
    else:
        cmds.append(FlatButton("Start", CMD_START, "play", filled=True, compact=phone))
    cmds.append(FlatButton("Copy endpoint", CMD_COPY, "copy", square=phone, compact=phone))
    cmds.append(FlatButton("Remove", CMD_REMOVE, "trash-2", danger=True, compact=phone))
    var tabs = PillTabs(materialize[TAB_TITLES](), materialize[TAB_ICONS](), tab_index(tab), TAB, materialize[TAB_HUES](), fill=phone)
    return TabHeader(tabs^, ActionGroup(cmds^, fill=phone), compact=phone)


def overview_view(st: Store, m: Model, phone: Bool, copies: Int, adding: Bool, new_label: String) -> View:
    var r = row_of(st, m)
    var fit = fit_of(st, m.name)
    var url = st.lan_endpoint if st.lan_endpoint != "" else st.endpoint_now()
    # Right now: the same four tiles, always in this order (metricsView)
    var req = r.requests_value if r.requests_value >= 0 else 0
    var tiles = StatGrid([StatTile("Requests", en_number(Float64(req)), "", "last 5 minutes"),
                          StatTile("Speed", en_number(r.tps_value) if r.tps_value >= 0 else String("—"), "tok/s" if r.tps_value >= 0 else String(""), "decode, median"),
                          StatTile("Latency p50", en_number(r.ttft_value) if r.ttft_value >= 0 else String("—"), "ms" if r.ttft_value >= 0 else String(""), "time to first token"),
                          StatTile("Memory", en_number(fit.this_gb, 1) if fit.this_gb > 0 else String("—"), "GB" if fit.this_gb > 0 else String(""), "GPU, this model")])
    var right_now = Panel([PanelTitle("gauge", "Right now", 1), tiles^])
    var tokens = Panel([PanelTitle("scroll-text", "Tokens", 1), SparklineView(SPARK, len(st.points(m.name)) * 1000 + Int(r.tps_value))])
    # About
    var unload = "never (pinned)" if m.pinned else (("after " + duration_short(m.keep_alive) + " idle") if m.keep_alive > 0 else String("—"))
    var vram = String("—")
    if fit.this_gb > 0:
        vram = en_number(fit.this_gb, 1) + " GB" + ((" · " + String(Int(rounded(fit.this_gb / fit.total_gb * 100, 0))) + "% of " + en_number(fit.total_gb, 1) + " GB") if fit.total_gb > 0 else String(""))
    var state_text = r.state_label + ((" · " + r.note) if r.note != "" else String(""))
    var keys = KEYS_COMPACT if phone else KEYS_WIDE
    # + label opens the sidebar's own field here (Name, then Enter)
    var labels = TagEditor(m.labels, REMOVE_LABEL, "" if adding else "label", ADD_LABEL)
    if adding:
        labels = VStack(labels^, OutlinedField(new_label, "Name, then Enter", NEW_LABEL_TEXT, NEW_LABEL_ENTER, icon="plus", focus=True), spacing=6).align(START).tag("new-label")
    var facts = FactList([Fact("Repository", FactText(r.repo if r.repo != "" else String("—")), keys),
                          Fact("Architecture", FactText(r.arch), keys),
                          Fact("Source", FactText(m.source if m.source != "" else String("—")), keys),
                          Fact("Unloads", FactText(unload), keys),
                          Fact("Endpoint", FactText(url), keys),
                          Fact("Reachable", HStack(FactText("LAN · HTTPS ·" if st.lan_endpoint != "" else "This machine only ·"), FactLink("Security ›", PLACE + 2), spacing=8), keys),
                          Fact("GPU memory", FactText(vram), keys),
                          Fact("State", StatusMark(state_text, GOOD if r.running else QUIET, mono=True, live=r.running), keys),
                          Fact("Labels", labels^, keys)])
    var about = Panel([PanelTitle("box", "About", 2), facts^])
    var figures: List[String] = ["this " + en_number(fit.this_gb, 1) + " GB" if fit.present else "no GPU found", ("others " + en_number(fit.others_gb, 1) + " GB") if fit.present else "",
                                 ("free " + en_number(fit.free_gb, 1) + " GB of " + en_number(fit.total_gb, 1) + " GB") if fit.present else ""]
    var gpu = Panel([PanelTitle("gauge", "GPU fit", 3), HStack(UsageBar(FIT, Int(fit.this_gb * 10) + Int(fit.total_gb * 1000), figures).grow(), spacing=0).fill().tag("gpu-fit")])
    var call = Panel([PanelTitle("terminal", "Call it", 4),
                      CopyRow("local" if st.lan_endpoint == "" else "https · lan", url, CMD_COPY),
                      LabeledValue("API key", "$MXC_API_KEY", "manage keys", KEYS),
                      CodePanel(chat_curl(url, m.name, "hi"), on_copy=COPY_CURL, copies=copies, copied=copies > 0)])
    return PanelGrid([PanelRow([right_now^, tokens^], compact=phone), PanelRow([about^, gpu^], compact=phone), call^], compact=phone)
