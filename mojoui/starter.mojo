# mojoui.starter: a starter, a folder of data with a story.json that says what it is, which an app offers on its Start
# screen (goal 62: the robot story on the hosted copy) or opens straight into a progressive guided tour (`steps`). Its
# tables are read once per process: App.init_shared() calls share_starter(folder), and every later read_table
# (mojoui.csvio) of one of its files, in any session or job, gets the same read-only columns (omxcore's SharedTable:
# shared by reference count) instead of reading the file again. A session's edits land in its own Frame overlay;
# nothing writes to the shared columns or to the files.
#
#   @staticmethod
#   def init_shared():
#       _ = share_starter(environment("OMX_STARTER"))          # (no folder: nothing)
#   var s = Starter.read(folder)                              # its words, files, links, questions, steps and conclusion
#   s.path(s.sheet)  → folder + "/fleet.csv"
#
# story.json: {"title", "start", "lead", "credit", "license", "source", "sheet": "fleet.csv", "tables": ["telemetry.parquet"],
#              "documents": "docs", "links": ["fleet.episode = telemetry.episode", …], "hero": "F00118",
#              "public_note": "CPU sample · {rows} runs", "download_url": "https://…", "download_label": "Download …",
#              "questions": [{"name": "episode_telemetry", "question": "…", "sql": "SELECT …"}, …],
#              "steps": [{"label", "headline", "body", "cta", "question", "links", "seek", "focus"}, …],
#              "conclusion": {"sql": "SELECT …", "headline": "{c1} of {c0} …", "kpi1_label": "…",
#                             "kpi2_title": "…", "kpi2_label": "…", "kpi3_public": "…", "kpi3_native": "…", "body": "…"}}

from omxcore import Catalog, sql, PlannerOptions
from mojoui.json import Json
from mojoui.csvio import share_file, shared_import
from mojoui.files import file_stem
from mojoui.sqlname import sql_name, quote_ident
from mojoui.shared import environment, exit_with


@fieldwise_init
struct Question(Copyable, Movable):
    """One of the story's questions: its words, the SQL that answers it, and the name its answer takes."""

    var name: String
    var question: String
    var sql: String


@fieldwise_init
struct TourStep(Copyable, Movable):
    """One step of a guided story tour (`steps` in story.json): its rail label, anchored callout copy, optional question
    name to run, links to add, video time to seek & pause (-1: none), and card roles to lift on the Board."""

    var label: String
    var headline: String
    var body: String
    var cta: String
    var question: String
    var links: List[String]
    var seek: Float64
    var focus: List[String]


@fieldwise_init
struct ConclusionSpec(Copyable, Movable):
    """Data-driven conclusion query & copy templates from story.json (`{c0}`, `{c1}`, `{pct}`, `{c2}`, `{c3}`, `{rows}`,
    `{extra_rows}`, `{hero}`), keeping domain column names, thresholds and copy out of `mojoui/`."""

    var sql: String          # 1-row aggregate returning up to 4 columns: c0 (denominator), c1 (numerator), c2 (check), c3 (peak/detail)
    var headline: String
    var kpi1_label: String
    var kpi2_title: String
    var kpi2_label: String
    var kpi3_public: String
    var kpi3_native: String
    var body: String

    def __init__(out self):
        self.sql = ""
        self.headline = "{c1} of {c0} ({pct}%)"
        self.kpi1_label = "matched rows"
        self.kpi2_title = "{c2}"
        self.kpi2_label = "secondary check"
        self.kpi3_public = "hosted sample"
        self.kpi3_native = "loaded dataset"
        self.body = ""


struct Starter(Copyable, Movable):
    var folder: String  # "": no starter
    var title: String
    var start: String  # the Start screen's button ("Start the story")
    var lead: String
    var credit: String
    var license: String
    var source: String
    var public_note: String  # badge shown on the hosted copy ("CPU sample · {rows} runs")
    var download_url: String  # optional native download URL on the conclusion card
    var download_label: String  # label for the download button
    var sheet: String  # the file the sheet opens (relative to the folder)
    var tables: List[String]  # files that become table cards (or shared SQL catalog tables during a tour)
    var documents: String  # a folder of documents ("": none)
    var links: List[String]  # typed links (mojoui.links), in order
    var videos: List[String]  # videos opened as cards before the links (relative to the folder; goal 68: a fleet's cameras)
    var hero: String  # the row the story opens on: the first cell that equals it, in the sheet's first column
    var questions: List[Question]
    var steps: List[TourStep]  # optional progressive guided tour steps
    var conclusion: ConclusionSpec

    def __init__(out self):
        self.folder = ""
        self.title = ""
        self.start = "Start the story"
        self.lead = ""
        self.credit = ""
        self.license = ""
        self.source = ""
        self.public_note = "Sample · {rows} rows"
        self.download_url = ""
        self.download_label = "Download desktop app"
        self.sheet = ""
        self.tables = List[String]()
        self.documents = ""
        self.links = List[String]()
        self.videos = List[String]()
        self.hero = ""
        self.questions = List[Question]()
        self.steps = List[TourStep]()
        self.conclusion = ConclusionSpec()

    @staticmethod
    def read(folder: String) raises -> Starter:
        """The starter in `folder` (its story.json); raises when there's none or it isn't one."""
        var s = Starter()
        s.folder = String(folder.rstrip("/"))
        var j = Json.parse(open(s.folder + "/story.json", "r").read())
        s.title = j.text(j.get(0, "title"))
        s.start = j.text(j.get(0, "start"), "Start the story")
        s.lead = j.text(j.get(0, "lead"))
        s.credit = j.text(j.get(0, "credit"))
        s.license = j.text(j.get(0, "license"))
        s.source = j.text(j.get(0, "source"))
        s.public_note = j.text(j.get(0, "public_note"), "Sample · {rows} rows")
        s.download_url = j.text(j.get(0, "download_url"))
        s.download_label = j.text(j.get(0, "download_label"), "Download desktop app")
        s.sheet = j.text(j.get(0, "sheet"))
        s.documents = j.text(j.get(0, "documents"))
        s.hero = j.text(j.get(0, "hero"))
        var t = j.get(0, "tables")
        for k in range(j.size(t) if t >= 0 else 0):
            s.tables.append(j.text(j.at(t, k)))
        var vs = j.get(0, "videos")
        for k in range(j.size(vs) if vs >= 0 else 0):
            s.videos.append(j.text(j.at(vs, k)))
        var l = j.get(0, "links")
        for k in range(j.size(l) if l >= 0 else 0):
            s.links.append(j.text(j.at(l, k)))
        var q = j.get(0, "questions")
        for k in range(j.size(q) if q >= 0 else 0):
            var n = j.at(q, k)
            s.questions.append(Question(j.text(j.get(n, "name"), "Question " + String(k + 1)), j.text(j.get(n, "question")), j.text(j.get(n, "sql"))))
        var st = j.get(0, "steps")
        for k in range(j.size(st) if st >= 0 else 0):
            var n = j.at(st, k)
            var slinks = List[String]()
            var ln = j.get(n, "links")
            for m in range(j.size(ln) if ln >= 0 else 0):
                slinks.append(j.text(j.at(ln, m)))
            var sfocus = List[String]()
            var foc = j.get(n, "focus")
            for m in range(j.size(foc) if foc >= 0 else 0):
                sfocus.append(j.text(j.at(foc, m)))
            s.steps.append(TourStep(
                j.text(j.get(n, "label"), "Step " + String(k + 1)),
                j.text(j.get(n, "headline")),
                j.text(j.get(n, "body")),
                j.text(j.get(n, "cta"), "Next →"),
                j.text(j.get(n, "question")),
                slinks^,
                j.real(j.get(n, "seek"), -1.0),
                sfocus^,
            ))
        var cn = j.get(0, "conclusion")
        if cn >= 0:
            s.conclusion = ConclusionSpec(
                j.text(j.get(cn, "sql")),
                j.text(j.get(cn, "headline"), "{c1} of {c0} ({pct}%)"),
                j.text(j.get(cn, "kpi1_label"), "matched rows"),
                j.text(j.get(cn, "kpi2_title"), "{c2}"),
                j.text(j.get(cn, "kpi2_label"), "secondary check"),
                j.text(j.get(cn, "kpi3_public"), "hosted sample"),
                j.text(j.get(cn, "kpi3_native"), "loaded dataset"),
                j.text(j.get(cn, "body")),
            )
        if s.title == "" or s.sheet == "":
            raise Error("story.json names no title or sheet")
        for name in s.files():
            if name.startswith("/") or name.find("..") >= 0:
                raise Error("story.json names a file outside its folder: " + name)
        return s^

    def files(self) -> List[String]:
        """Its sheet, its tables and its documents folder, by their names in story.json."""
        var out = List[String]()
        out.append(self.sheet)
        for t in self.tables:
            out.append(t)
        if self.documents != "":
            out.append(self.documents)
        for v in self.videos:
            out.append(v)
        return out^

    def has(self) -> Bool:
        return self.folder != ""

    def has_tour(self) -> Bool:
        return len(self.steps) > 0

    def question_index(self, name: String) -> Int:
        if name == "":
            return -1
        for k in range(len(self.questions)):
            if self.questions[k].name == name:
                return k
        return -1

    def path(self, name: String) -> String:
        """A file of the starter, by its name in story.json."""
        return self.folder + "/" + name

    def table_paths(self) -> List[String]:
        var out = List[String]()
        for t in self.tables:
            out.append(self.path(t))
        return out^


def share_starter(folder: String) -> Int:
    """App.init_shared(): the starter's sheet and tables read once for the whole process (mojoui.csvio.share_file);
    how many files it shared (0: no folder, or not a starter: said on stdout). Also warms the SQL planner over the
    shared tables in an isolated try-block so a warm-up glitch never stops the hosted copy."""
    if folder == "":
        return 0
    try:
        var s = Starter.read(folder)
        var n = 0
        var names = List[String]()
        names.append(s.sheet)
        for t in s.tables:
            names.append(t)
        for name in names:
            var rows = share_file(s.path(name))
            print("STARTER: shared " + name + " (" + String(rows) + " rows)", flush=True)
            n += 1
        try:
            var catalog = Catalog()
            for name in names:
                var sh = shared_import(s.path(name))
                if sh:
                    catalog.add_table(sql_name(file_stem(name)), sh.value().table)
            var root_sql = sql_name(file_stem(s.sheet))
            if root_sql != "":
                _ = sql(catalog, "SELECT COUNT(*) FROM " + quote_ident(root_sql), PlannerOptions())
            for step in s.steps:
                var qi = s.question_index(step.question)
                if qi >= 0 and s.questions[qi].sql != "":
                    _ = sql(catalog, "SELECT * FROM (" + s.questions[qi].sql + ") AS _warm LIMIT 1", PlannerOptions())
            if s.conclusion.sql != "":
                _ = sql(catalog, s.conclusion.sql, PlannerOptions())
        except w:
            print("STARTER: warm-up skipped: " + String(w), flush=True)
        return n
    except e:
        print("STARTER: not loaded: " + String(e), flush=True)
        if environment("MOJOUI_PUBLIC") == "1":  # (a public copy without its shared starter would read it once a visitor)
            print("STARTER: a public copy needs its starter: stopping", flush=True)
            exit_with(1)
        return 0
