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
#   var s = Starter.read(folder)                              # its words, files, links, questions and steps
#   s.path(s.sheet)  → folder + "/fleet.csv"
#
# story.json: {"title", "start", "lead", "credit", "license", "source", "sheet": "fleet.csv", "tables": ["telemetry.parquet"],
#              "documents": "docs", "links": ["fleet.episode = telemetry.episode", …], "hero": "F00118",
#              "public_note": "CPU sample · {rows} runs", "download_url": "https://…", "download_label": "Download …",
#              "questions": [{"name": "episode_telemetry", "question": "…", "sql": "SELECT …"}, …],
#              "link_url": "https://…", "link_label": "Watch …" (the last step's main button, when there is one),
#              "steps": [{"label", "headline", "body", "cta", "questions": ["name", …], "links", "seek", "focus",
#                         "figures": [{"title": "13.7%", "label": "…", "bar": 68}, …]}, …]}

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
struct Figure(Copyable, Movable):
    """One of a step's results, said large over its words; `bar` draws its share under it, 0 to 100 (-1: no bar)."""

    var title: String
    var label: String
    var bar: Int


@fieldwise_init
struct TourStep(Copyable, Movable):
    """One step of a guided story tour (`steps` in story.json): its rail label, anchored callout copy, the questions it
    runs (by name; each answer is a card), links to add, video time to seek & pause (-1: it plays), the card roles to lift
    on the Board, and the figures its callout shows."""

    var label: String
    var headline: String
    var body: String
    var cta: String
    var questions: List[String]
    var links: List[String]
    var seek: Float64
    var focus: List[String]
    var figures: List[Figure]


struct Starter(Copyable, Movable):
    var folder: String  # "": no starter
    var title: String
    var start: String  # the Start screen's button ("Start the story")
    var lead: String
    var credit: String
    var license: String
    var source: String
    var public_note: String  # badge shown on the hosted copy ("CPU sample · {rows} runs")
    var download_url: String  # optional native download URL on the tour's last step
    var download_label: String  # label for the download button
    var link_url: String  # a page the last step sends people to ("": none), its main button
    var link_label: String
    var sheet: String  # the file the sheet opens (relative to the folder)
    var tables: List[String]  # files that become table cards (or shared SQL catalog tables during a tour)
    var documents: String  # a folder of documents ("": none)
    var links: List[String]  # typed links (mojoui.links), in order
    var videos: List[String]  # videos opened as cards before the links (relative to the folder; goal 68: a fleet's cameras)
    var hero: String  # the row the story opens on: the first cell that equals it, in the sheet's first column
    var questions: List[Question]
    var steps: List[TourStep]  # optional progressive guided tour steps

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
        self.link_url = ""
        self.link_label = "Learn more"
        self.sheet = ""
        self.tables = List[String]()
        self.documents = ""
        self.links = List[String]()
        self.videos = List[String]()
        self.hero = ""
        self.questions = List[Question]()
        self.steps = List[TourStep]()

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
        s.link_url = j.text(j.get(0, "link_url"))
        s.link_label = j.text(j.get(0, "link_label"), "Learn more")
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
            var sasks = List[String]()
            var qn = j.get(n, "questions")
            for m in range(j.size(qn) if qn >= 0 else 0):
                sasks.append(j.text(j.at(qn, m)))
            var figures = List[Figure]()
            var fg = j.get(n, "figures")
            for m in range(j.size(fg) if fg >= 0 else 0):
                var f = j.at(fg, m)
                figures.append(Figure(j.text(j.get(f, "title")), j.text(j.get(f, "label")), Int(j.real(j.get(f, "bar"), -1.0))))
            s.steps.append(TourStep(
                j.text(j.get(n, "label"), "Step " + String(k + 1)),
                j.text(j.get(n, "headline")),
                j.text(j.get(n, "body")),
                j.text(j.get(n, "cta"), "Next →"),
                sasks^,
                slinks^,
                j.real(j.get(n, "seek"), -1.0),
                sfocus^,
                figures^,
            ))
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
                for name in step.questions:
                    var qi = s.question_index(name)
                    if qi >= 0 and s.questions[qi].sql != "":
                        _ = sql(catalog, s.questions[qi].sql, PlannerOptions())
        except w:
            print("STARTER: warm-up skipped: " + String(w), flush=True)
        return n
    except e:
        print("STARTER: not loaded: " + String(e), flush=True)
        if environment("MOJOUI_PUBLIC") == "1":  # (a public copy without its shared starter would read it once a visitor)
            print("STARTER: a public copy needs its starter: stopping", flush=True)
            exit_with(1)
        return 0
