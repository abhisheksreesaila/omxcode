# mojoui.starterpanel: a starter's Start card, inspector Story panel, set-up chain, and Option B guided tour
# (Top Story Rail + Anchored Callout Card with the step's figures). Retires the Starter story app-local debt so any
# app with a Board can offer a starter dataset or progressive walkthrough without domain hardcoding in `mojoui/`.

from mojoui.app import Event
from mojoui.charts import grouped
from mojoui.csvio import shared_import
from mojoui.files import file_stem
from mojoui.links import Links
from mojoui.sqlname import sql_name
from mojoui.starter import Starter, Figure
from mojoui.tablecard import TableCards
from mojoui.view import (View, Text, Button, Icon, Card, HStack, VStack, Spacer, Divider, ProgressBar,
                         TITLE, HEADLINE, BODY, CAPTION, PROMINENT, SUBTLE, TOOL_INLINE_ON,
                         TONE_ACCENT, TONE_STRONG, CENTER, START, STRETCH)

comptime STORY_NONE = 0
comptime STORY_SHEET = 1
comptime STORY_TABLES = 2
comptime STORY_DOCS = 3
comptime STORY_READY = 4

comptime STORY_RAIL_H = 38
comptime STORY_RAIL_PHONE_H = 85
comptime STORY_PHONE_W = 760
comptime STORY_MAX_QUESTIONS = 10
comptime STORY_MAX_STEPS = 8

# Message offsets from msg_base (SP_MESSAGES = 32)
comptime SP_START = 0
comptime SP_TOGGLE = 1
comptime SP_NEXT = 2
comptime SP_BACK = 3
comptime SP_SKIP = 4
comptime SP_RESTART = 5
comptime SP_SQL_TOGGLE = 6
comptime SP_EXPLORE = 7
comptime SP_DOWNLOAD = 8
comptime SP_LINK = 9
comptime SP_STEP_BASE = 10  # + 0..7: jump to step k from the top rail
comptime SP_RUN_BASE = 20   # + 0..9: run starter question k from the inspector
comptime SP_MESSAGES = 32

# Actions returned by StarterPanel.update()
comptime SP_ACT_NONE = 0
comptime SP_ACT_START = 1
comptime SP_ACT_TOGGLE = 2
comptime SP_ACT_STEP = 3
comptime SP_ACT_SKIP = 4
comptime SP_ACT_RESTART = 5
comptime SP_ACT_EXPLORE = 6
comptime SP_ACT_DOWNLOAD = 7
comptime SP_ACT_SQL = 8
comptime SP_ACT_QUESTION = 9
comptime SP_ACT_LINK = 10


def know_starter_tables(starter: Starter, mut links: Links, has_page: Bool, page_name: String, ref tables: TableCards):
    """Registers shared starter tables in `links` only when neither the page's own table nor any open `TableCard`
    already carries that SQL name, so a user's own `telemetry.csv` keeps its columns and links."""
    var page_sql = sql_name(page_name) if has_page else String("")
    var page_stem_sql = sql_name(file_stem(page_name)) if has_page else String("")
    for p in starter.table_paths():
        var st_name = file_stem(p)
        var st_sql = sql_name(st_name)
        if has_page and (page_sql == st_sql or page_stem_sql == st_sql):
            continue
        var on_board = False
        for k in range(len(tables)):
            var cname = tables.cards[k].name
            if sql_name(cname) == st_sql or sql_name(file_stem(cname)) == st_sql:
                on_board = True
                break
        if on_board:
            continue
        var sh = shared_import(p)
        if sh:
            var cols = List[String]()
            for col in sh.value().columns:
                cols.append(col.name)
            _ = links.know(st_name, cols)


def rail_height(win_w: Int) -> Int:
    """Height of the Option B story rail: 2 compact rows on narrow/phone viewports, 1 slim row on laptop/desktop."""
    return STORY_RAIL_PHONE_H if win_w < STORY_PHONE_W else STORY_RAIL_H


struct StarterPanel(Copyable, Movable):
    var msg_base: Int
    var phase: Int
    var tables_landed: Int
    var inspector_open: Bool
    var tour_active: Bool
    var tour_step: Int
    var sql_open: Bool
    var asked_question: Int

    def __init__(out self, msg_base: Int):
        self.msg_base = msg_base
        self.phase = STORY_NONE
        self.tables_landed = 0
        self.inspector_open = False
        self.tour_active = False
        self.tour_step = 0
        self.sql_open = False
        self.asked_question = -1

    def owns(self, message: Int) -> Bool:
        return self.msg_base <= message < self.msg_base + SP_MESSAGES

    def begin(mut self, starter: Starter):
        """Starts a starter's setup chain; enters Step 1 of the guided tour when `starter.has_tour()`."""
        self.phase = STORY_SHEET
        self.tables_landed = 0
        self.sql_open = False
        if starter.has_tour():
            self.tour_active = True
            self.tour_step = 0
            self.inspector_open = False
        else:
            self.tour_active = False
            self.inspector_open = True

    def begin_tour(mut self, starter: Starter):
        """Enters or restarts the guided tour at Step 1 (0-based step 0)."""
        if not starter.has_tour():
            return
        self.tour_active = True
        self.tour_step = 0
        self.sql_open = False
        self.inspector_open = False

    def step(self, starter: Starter) -> Int:
        """The tour's step, held within the story's steps."""
        return min(max(self.tour_step, 0), max(len(starter.steps) - 1, 0))

    def step_sql(self, starter: Starter) -> String:
        """The SQL behind the step: every question it runs, one after the other."""
        if not starter.has_tour():
            return ""
        var out = String("")
        for name in starter.steps[self.step(starter)].questions:
            var q = starter.question_index(name)
            if q >= 0:
                out += ("\n\n" if out != "" else "") + starter.questions[q].sql
        return out

    def callout_height(self, starter: Starter, w: Int) -> Int:
        """The room the step's callout needs on a Board `w` wide: the Board places cards by their heights, so it's reckoned
        here from the words, the figures and the SQL (a letter is about 6.6 pt wide in the body, 6 in a caption)."""
        if not starter.has_tour():
            return 0
        ref step = starter.steps[self.step(starter)]
        var narrow = w < STORY_PHONE_W
        var inner = max(w - 32, 200)
        var h = 142 + 19 * (step.body.count_codepoints() * 66 // (inner * 10) + 1)
        if step.headline.count_codepoints() * 11 > inner:
            h += 28
        if len(step.figures) > 0:
            var each = inner if narrow else (inner - 24 * (len(step.figures) - 1)) // len(step.figures)
            var tallest = 0
            for f in step.figures:
                var fh = 34 + 17 * (f.label.count_codepoints() * 6 // each + 1) + (12 if f.bar >= 0 else 0)
                tallest = tallest + fh + 10 if narrow else max(tallest, fh)
            h += tallest + 8
        if narrow and self.step(starter) == len(starter.steps) - 1:
            h += 80  # (the last step's buttons take three rows)
        if self.sql_open:
            h += 17 * (self.step_sql(starter).count_codepoints() * 6 // inner + 3) + 8
        return h

    def focuses(self, starter: Starter, role: String) -> Bool:
        """True when `role` is spotlighted (`TONE_LIFT`) in the active tour step."""
        if not self.tour_active or not starter.has_tour() or self.tour_step < 0 or self.tour_step >= len(starter.steps):
            return False
        for f in starter.steps[self.tour_step].focus:
            if f == role:
                return True
        return False

    def update(mut self, event: Event, starter: Starter) -> Int:
        if not self.owns(event.message):
            return SP_ACT_NONE
        var m = event.message - self.msg_base
        self.asked_question = -1
        if m == SP_START:
            return SP_ACT_START
        if m == SP_TOGGLE:
            self.inspector_open = not self.inspector_open
            return SP_ACT_TOGGLE
        if m == SP_SQL_TOGGLE:
            self.sql_open = not self.sql_open
            return SP_ACT_SQL
        if m == SP_NEXT and starter.has_tour():
            if self.tour_step + 1 < len(starter.steps):
                self.tour_step += 1
                self.sql_open = False
                return SP_ACT_STEP
            self.tour_active = False
            self.sql_open = False
            return SP_ACT_EXPLORE
        if m == SP_BACK and starter.has_tour():
            if self.tour_step > 0:
                self.tour_step -= 1
                self.sql_open = False
                return SP_ACT_STEP
            return SP_ACT_NONE
        if SP_STEP_BASE <= m < SP_STEP_BASE + STORY_MAX_STEPS and starter.has_tour():
            var target = m - SP_STEP_BASE
            if 0 <= target < len(starter.steps) and target != self.tour_step:
                self.tour_step = target
                self.tour_active = True
                self.sql_open = False
                return SP_ACT_STEP
            return SP_ACT_NONE
        if m == SP_SKIP:
            self.tour_active = False
            self.sql_open = False
            return SP_ACT_SKIP
        if m == SP_EXPLORE:
            self.tour_active = False
            self.sql_open = False
            return SP_ACT_EXPLORE
        if m == SP_RESTART and starter.has_tour():
            self.tour_active = True
            self.tour_step = 0
            self.sql_open = False
            return SP_ACT_RESTART
        if m == SP_DOWNLOAD:
            return SP_ACT_DOWNLOAD
        if m == SP_LINK:
            return SP_ACT_LINK
        if SP_RUN_BASE <= m < SP_RUN_BASE + STORY_MAX_QUESTIONS:
            var q = m - SP_RUN_BASE
            if q < len(starter.questions):
                self.asked_question = q
                return SP_ACT_QUESTION
        return SP_ACT_NONE

    def start_card(self, starter: Starter) -> View:
        """The Start screen's starter card."""
        return Card(
            HStack(
                Icon("play", 24),
                VStack(
                    Text(starter.title, HEADLINE),
                    Text(starter.lead, CAPTION),
                    Text(starter.credit, CAPTION),
                    spacing=4,
                ).align(START),
                Spacer(),
                Button(starter.start, self.msg_base + SP_START, PROMINENT, icon="play").tag("story-start"),
                spacing=16,
            ).fill().align(CENTER),
            spacing=0,
        ).fill().tag("starter")

    def inspector_panel(self, starter: Starter) -> List[View]:
        """The inspector's Story section: the starter's questions with SQL + Run, plus Restart tour when available."""
        var parts = List[View]()
        parts.append(Text(starter.title, HEADLINE))
        if starter.lead != "":
            parts.append(Text(starter.lead, CAPTION))
        if starter.has_tour():
            parts.append(
                HStack(
                    Button("Restart guided tour", self.msg_base + SP_RESTART, SUBTLE, icon="rotate-cw").tag("story-restart-tour"),
                    Spacer(),
                ).fill()
            )
        for k in range(min(len(starter.questions), STORY_MAX_QUESTIONS)):
            parts.append(
                VStack(
                    Text(starter.questions[k].question),
                    Text(starter.questions[k].sql, CAPTION),
                    HStack(
                        Spacer(),
                        Button("Run", self.msg_base + SP_RUN_BASE + k, SUBTLE, icon="play").tag("run-question-" + String(k + 1)),
                    ).fill(),
                    spacing=6,
                ).fill().align(START).tag("question-" + String(k + 1))
            )
        if starter.credit != "":
            parts.append(Text(starter.credit, CAPTION))
        var out = List[View]()
        out.append(VStack(parts^, spacing=14).fill().align(START).tag("questions"))
        return out^

    def rail_view(self, starter: Starter, public: Bool = False, sample_rows: Int = 0, win_w: Int = 1440, brand: String = "") -> View:
        """Option B Top Story Rail directly below the ribbon: wraps cleanly into 2 compact rows on phone (`win_w < 760`),
        single slim 38 pt row on laptop/desktop."""
        var total = min(len(starter.steps), STORY_MAX_STEPS)
        var badge = starter.public_note.replace("{rows}", grouped(sample_rows))
        if win_w < STORY_PHONE_W:
            var r1 = List[View]()
            for k in range(total):
                var done = k < self.tour_step
                var active = k == self.tour_step
                var lbl = ("✓" if done else String(k + 1))
                r1.append(
                    Button(lbl, self.msg_base + SP_STEP_BASE + k, TOOL_INLINE_ON if active else SUBTLE)
                    .tag("tour-step-" + String(k + 1))
                    .tooltip(starter.steps[k].label)
                )
            r1.append(Spacer())
            r1.append(Button("Skip", self.msg_base + SP_SKIP, SUBTLE, icon="close").tag("tour-skip"))
            var cur_lbl = starter.steps[min(max(self.tour_step, 0), max(total - 1, 0))].label if total > 0 else starter.title
            var r2 = List[View]()
            r2.append(Text(cur_lbl, CAPTION).tone(TONE_STRONG).tag("rail-title"))
            r2.append(Spacer())
            if public and badge != "":
                r2.append(Text(badge, CAPTION).tone(TONE_ACCENT).tag("sample-pill"))
            return VStack(
                HStack(r1^, spacing=6).padding(0, 10).fill().align(CENTER).height(44),
                HStack(r2^, spacing=6).padding(0, 10).fill().align(CENTER).height(40),
                Divider().fill(),
                spacing=0,
            ).fill().height(STORY_RAIL_PHONE_H).tag("story-rail")

        var row = List[View]()
        if brand != "":
            row.append(Text(brand, HEADLINE).tag("rail-brand"))
            row.append(Text("·", CAPTION))
        row.append(Text(starter.title, CAPTION).tone(TONE_STRONG).tag("rail-title"))
        for k in range(total):
            var done = k < self.tour_step
            var active = k == self.tour_step
            var prefix = ("✓ " if done else String(k + 1) + " · ")
            row.append(
                Button(prefix + starter.steps[k].label, self.msg_base + SP_STEP_BASE + k, TOOL_INLINE_ON if active else SUBTLE)
                .tag("tour-step-" + String(k + 1))
                .tooltip("Step " + String(k + 1) + " of " + String(total) + ": " + starter.steps[k].headline)
            )
        row.append(Spacer())
        if public and badge != "":
            row.append(Text(badge, CAPTION).tone(TONE_ACCENT).tag("sample-pill"))
        row.append(
            Button("Skip tour", self.msg_base + SP_SKIP, SUBTLE, icon="close")
            .tag("tour-skip")
            .tooltip("Exit the guided walkthrough and explore all tools freely")
        )
        return VStack(
            HStack(row^, spacing=8).padding(4, 12).fill().align(CENTER).height(STORY_RAIL_H - 1),
            Divider().fill(),
            spacing=0,
        ).fill().height(STORY_RAIL_H).tag("story-rail")

    def figure_view(self, f: Figure) -> View:
        var parts = List[View]()
        parts.append(Text(f.title, TITLE).tone(TONE_ACCENT))
        if f.bar >= 0:
            parts.append(ProgressBar(min(f.bar, 100)).fill())
        parts.append(Text(f.label, CAPTION))
        return VStack(parts^, spacing=4).align(START).grow().tag("tour-figure")

    def callout_view(self, starter: Starter, public: Bool = False, w: Int = 1280) -> View:
        """Option B Anchored Callout: the step's words, its figures, the SQL behind it and the way on, on a Board `w` wide.
        The last step ends the tour: its main button is the story's link when it has one, else Explore."""
        if not starter.has_tour():
            return VStack()
        var idx = self.step(starter)
        var last = idx == len(starter.steps) - 1
        var narrow = w < STORY_PHONE_W
        ref step = starter.steps[idx]
        var sql_text = self.step_sql(starter)
        var head_row = List[View]()
        head_row.append(
            Text("STEP " + String(idx + 1) + " OF " + String(len(starter.steps)) + " · " + step.label.upper(), CAPTION)
            .tone(TONE_ACCENT)
            .tag("tour-eyebrow")
        )
        head_row.append(Spacer())
        if sql_text != "":
            head_row.append(
                Button("Hide SQL" if self.sql_open else "Show SQL", self.msg_base + SP_SQL_TOGGLE, SUBTLE, icon="terminal")
                .tag("tour-sql-toggle")
                .tooltip("View the SQL query behind this step")
            )
        var parts = List[View]()
        parts.append(HStack(head_row^, spacing=8).fill().align(CENTER))
        parts.append(Text(step.headline, TITLE).tag("tour-headline"))
        if len(step.figures) > 0:
            var figures = List[View]()
            for f in step.figures:
                figures.append(self.figure_view(f))
            parts.append((VStack(figures^, spacing=10).align(STRETCH) if narrow else HStack(figures^, spacing=24).align(START)).fill().tag("tour-figures"))
        parts.append(Text(step.body, BODY).tag("tour-body"))
        if self.sql_open and sql_text != "":
            parts.append(Text(sql_text, CAPTION).tag("tour-sql"))

        var ways = List[View]()  # (back, and on the last step the side roads)
        if idx > 0:
            ways.append(Button("Back", self.msg_base + SP_BACK, SUBTLE, icon="back").tag("tour-back"))
        if last:
            ways.append(Button("Restart", self.msg_base + SP_RESTART, SUBTLE, icon="rotate-cw").tag("tour-restart"))
        ways.append(Spacer())
        if last and public and starter.download_url != "":
            ways.append(Button(starter.download_label, self.msg_base + SP_DOWNLOAD, SUBTLE, icon="download").tag("tour-download"))
        var on = List[View]()
        var linked = last and starter.link_url != ""
        on.append(Button(step.cta, self.msg_base + SP_NEXT, SUBTLE if linked else PROMINENT, icon="chevron-right").tag("tour-explore" if last else "tour-next"))
        if linked:
            on.append(Button(starter.link_label, self.msg_base + SP_LINK, PROMINENT, icon="play").tag("tour-link"))
        if narrow and last:
            parts.append(HStack(ways^, spacing=6).fill().align(CENTER))
            on.insert(0, Spacer())
            parts.append(HStack(on^, spacing=6).fill().align(CENTER))
        else:
            for v in on:
                ways.append(v.copy())
            parts.append(HStack(ways^, spacing=8).fill().align(CENTER))
        return Card(parts^, spacing=8).tag("tour-callout")
