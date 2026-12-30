# mojoui.episodelist: which episodes of a LeRobot dataset to keep and which to drop, handed to the tools that train on it (robotics
# round 2, L1): the list as Parquet and CSV, and the line that makes a dataset without the dropped ones.
#
#   var c = EpisodeColumns(sheet)                   # c.known(): the rows name episodes; c.label: their keep / drop column, if there is one
#   var l = listed(sheet, rows, c)                  # List[Listed]: episode, label ("keep", "drop", …), by ("you", "learned", "shown")
#   delete_command(root, drops(l))                  # lerobot-edit-dataset … ("" when there is none to write)
#   var job = list_job(sheet, rows, folder, name, root)    # <name>_<UTC stamp>.parquet, .csv (and .json for a long list)
#
# A table with a `verdict` column lists the rows that have one: what a person wrote, and where they wrote nothing, what Learn
# filled in (`verdict (learned)`). A table without one (a question's answer: "these never closed the gripper") lists every row on
# screen as a drop.
#
# The command is LeRobot's own (lerobot 0.7.0, scripts/lerobot_edit_dataset.py; run on a small dataset, D-12103): it writes a new
# dataset beside the old one and leaves the old one as it is. A list too long for one word of a command line goes in a JSON file
# the same program reads (--config_path).

from omxcore import Job, JobBody, JobCtl, Table, UNCOMPRESSED, write_parquet, INT as MX_INT, TEXT as MX_TEXT
from mojoui.charts import grouped
from mojoui.clock import now_ns, wall_seconds
from mojoui.files import file_name
from mojoui.handoff import RowsExported, export_name, safe_path, shell_quote
from mojoui.hfdataset import hub_file
from mojoui.json import json_string
from mojoui.learn import learned_name
from mojoui.shared import make_dir
from mojoui.sheet import INT, Sheet, TEXT
from mojoui.uijobs import start_ui_job

comptime VERDICT = "verdict"
comptime KEEP = "keep"
comptime DROP = "drop"
comptime LINE_MOST = 100_000  # bytes of indices one command line takes (Linux: 131,072 a word)


@fieldwise_init
struct Listed(Copyable, Movable):
    var episode: Int
    var label: String
    var by: String  # "you", "learned", or "shown" (a table without labels: the rows on screen)


struct EpisodeColumns(Copyable, Movable):
    var episode: Int
    var label: Int  # -1: the table has no verdicts
    var learned: Int

    def __init__(out self, s: Sheet):
        self.episode = -1
        for n in ["episode", "episode_index"]:
            var c = s.index(n)
            if self.episode < 0 and c >= 0 and s.kind(c) == INT:
                self.episode = c
        self.label = _text(s, VERDICT)
        self.learned = _text(s, learned_name(VERDICT)) if self.label >= 0 else -1

    def known(self) -> Bool:
        return self.episode >= 0


def _text(s: Sheet, name: String) -> Int:
    var c = s.index(name)
    return c if c >= 0 and s.kind(c) == TEXT else -1


def _word(s: Sheet, c: Int, r: Int) -> String:
    return String(s.plain_text(c, r).strip()) if c >= 0 and not s.is_null(c, r) else String("")


def listed(s: Sheet, order: Optional[List[Int]], c: EpisodeColumns, ctl: JobCtl = JobCtl()) raises -> List[Listed]:
    """The rows' episodes and labels, each episode once, in the order shown (`order`: the sheet's rows; None: all of them)."""
    var out = List[Listed]()
    var seen = Dict[Int, Bool]()
    if not c.known():
        return out^
    for i in range(len(order.value()) if order else s.rows()):
        if i % 4096 == 0:
            ctl.check()
        var r = order.value()[i] if order else i
        if r < 0 or r >= s.rows() or not s.alive(r) or s.is_null(c.episode, r):
            continue
        var label = String(DROP)
        var by = String("shown")
        if c.label >= 0:
            label = _word(s, c.label, r)
            by = "you"
            if label == "":
                label = _word(s, c.learned, r)
                by = "learned"
            if label == "":
                continue
        var e = Int(s.value(c.episode, r))
        if e < 0 or e in seen:
            continue
        seen[e] = True
        out.append(Listed(e, label, by))
    return out^


def drops(l: List[Listed]) -> List[Int]:
    """The dropped episodes, lowest first."""
    var out = List[Int]()
    for x in l:
        if x.label.lower() == DROP:
            out.append(x.episode)
    sort(out)
    return out^


def _indices(episodes: List[Int]) -> String:
    var s = String("[")
    for i in range(len(episodes)):
        s += (", " if i > 0 else "") + String(episodes[i])
    return s + "]"


def _repo(root: String) -> String:
    """A name LeRobot takes for a dataset on disk (letters, digits, - _ . only)."""
    var out = String("local/")
    for ch in file_name(root).codepoint_slices():
        var o = Int(ch.as_bytes()[0])
        out += String(ch) if (48 <= o <= 57) or (65 <= o <= 90) or (97 <= o <= 122) or o == 45 or o == 95 or o == 46 else String("-")
    return out


def dataset_folder(root: String) -> String:
    """The dataset's folder as a command may name it, without a slash at its end; "" when there's none, or no line may hold it."""
    var r = String(root.rstrip("/"))
    return r if safe_path(r) else String("")


def delete_command(root: String, episodes: List[Int], config: String = "") -> String:
    """The line that writes <root>_kept, the dataset without `episodes` ("" for no episodes, a path no line may hold, or a list too
    long for a line when there's no `config`: the JSON file list_job wrote for it)."""
    var at = dataset_folder(root)
    if len(episodes) == 0 or at == "":
        return ""
    if config != "":
        return "lerobot-edit-dataset --config_path " + shell_quote(config) if safe_path(config) else String("")
    var which = _indices(episodes)
    if which.byte_length() > LINE_MOST:
        return ""
    var hub = hub_file(at)
    if hub:  # (opened by its link: here are parts of its files only, so LeRobot gets the dataset itself, by its name)
        return ("lerobot-edit-dataset --repo_id " + shell_quote(hub.value().repo) + " --new_repo_id " + shell_quote(_repo(hub.value().repo) + "_kept")
                + " --operation.type delete_episodes --operation.episode_indices " + shell_quote(which))
    return ("lerobot-edit-dataset --repo_id " + shell_quote(_repo(at)) + " --root " + shell_quote(at) + " --new_repo_id " + shell_quote(_repo(at) + "_kept") + " --new_root "
            + shell_quote(at + "_kept") + " --operation.type delete_episodes --operation.episode_indices " + shell_quote(which))


def delete_config(root: String, episodes: List[Int]) -> String:
    """The same as a JSON file for --config_path."""
    var at = dataset_folder(root)
    var hub = hub_file(at)
    if hub:
        return ("{\"repo_id\": " + json_string(hub.value().repo) + ", \"new_repo_id\": " + json_string(_repo(hub.value().repo) + "_kept")
                + ",\n \"operation\": {\"type\": \"delete_episodes\", \"episode_indices\": " + _indices(episodes) + "}}\n")
    return ("{\"repo_id\": " + json_string(_repo(at)) + ", \"root\": " + json_string(at) + ", \"new_repo_id\": " + json_string(_repo(at) + "_kept") + ", \"new_root\": "
            + json_string(at + "_kept") + ",\n \"operation\": {\"type\": \"delete_episodes\", \"episode_indices\": " + _indices(episodes) + "}}\n")


def counted(l: List[Listed]) -> String:
    """"172 dropped, 12 kept (40 of them learned)"."""
    var dropped = 0
    var kept = 0
    var learned = 0
    for x in l:
        var w = x.label.lower()
        dropped += 1 if w == DROP else 0
        kept += 1 if w == KEEP else 0
        learned += 1 if x.by == "learned" else 0
    var said = grouped(dropped) + " dropped, " + grouped(kept) + " kept"
    if dropped + kept < len(l):
        said += ", " + grouped(len(l) - dropped - kept) + " labelled something else"
    return said + (" (" + grouped(learned) + " of them learned)" if learned > 0 else String(""))


struct ListJob(JobBody):
    comptime Out = RowsExported
    var sheet: Sheet
    var order: Optional[List[Int]]
    var folder: String
    var name: String
    var root: String
    var together: Bool

    def __init__(out self, var sheet: Sheet, var order: Optional[List[Int]], folder: String, name: String, root: String, together: Bool):
        self.sheet = sheet^
        self.order = order^
        self.folder = folder
        self.name = name
        self.root = root
        self.together = together

    def run(mut self, ctl: JobCtl) raises -> RowsExported:
        var t0 = now_ns()
        var l = listed(self.sheet, self.order, EpisodeColumns(self.sheet), ctl)
        if len(l) == 0:
            raise Error("no row is labelled yet: write keep or drop in " + VERDICT)
        var t = Table.empty()
        var a = t.add_column("episode_index", MX_INT)
        var b = t.add_column("label", MX_TEXT)
        var c = t.add_column("labelled_by", MX_TEXT)
        for x in l:
            t.append(a, Int64(x.episode))
            t.append_text(b, x.label)
            t.append_text(c, x.by)
        var base = export_name(self.folder, self.name, Int(wall_seconds()))
        var into = self.folder
        if self.together:
            into = base
            make_dir(into)
            base = into + "/" + file_name(into)
        write_parquet(base + ".parquet", t, "", UNCOMPRESSED)
        Sheet(t^.share(), False).write_csv(base + ".csv")
        var gone = drops(l)
        var line = delete_command(self.root, gone)
        if line == "" and len(gone) > 0 and dataset_folder(self.root) != "":  # (too long for a line: the JSON the same program reads)
            with open(base + ".json", "w") as f:
                f.write(delete_config(self.root, gone))
            line = delete_command(self.root, gone, base + ".json")
        var r = RowsExported(into, base + ".parquet", base + ".csv", len(l), 0)
        r.said = counted(l)
        r.line = line
        r.ms = Float64(now_ns() - t0) / 1e6
        return r^


def list_job(sheet: Sheet, order: Optional[List[Int]], folder: String, name: String, root: String, together: Bool = False) -> Job[RowsExported]:
    """The list and its command, on a thread of their own. `root`: the dataset's folder ("": not known, so no command)."""
    return start_ui_job(ListJob(sheet.snapshot(), order.copy(), folder, name, root, together))
