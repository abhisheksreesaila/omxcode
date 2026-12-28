# mojoui.starterpanel: a starter's Start card, inspector Story panel, set-up chain, and its walkthrough: a welcome, then
# the light going from stop to stop (mojoui.overlays.Spotlight) under a rail of chapters, then, for who explores on their
# own, a short look around. The words are story.json's, so any app with a Board can offer one without domain hardcoding.
#
#   a stop is lit by what the app calls it: the app turns roles into tags (lit_tags) and hands them to stop_view()

from mojoui.app import Event
from mojoui.charts import grouped
from mojoui.csvio import shared_import
from mojoui.files import file_stem
from mojoui.links import Links
from mojoui.sqlname import sql_name
from mojoui.overlays import Spotlight
from mojoui.starter import Starter, Figure, TourStep
from mojoui.tablecard import TableCards
from mojoui.view import (View, Text, Button, Icon, Card, HStack, VStack, Spacer, Divider, ProgressBar,
                         TITLE, HEADLINE, BODY, CAPTION, PROMINENT, SUBTLE, TOOL_INLINE_ON,
                         TONE_ACCENT, TONE_STRONG, TONE_WARN, CENTER, START, STRETCH)

comptime STORY_NONE = 0
comptime STORY_SHEET = 1
comptime STORY_TABLES = 2
comptime STORY_DOCS = 3
comptime STORY_READY = 4

comptime STORY_RAIL_H = 38
comptime STORY_RAIL_PHONE_H = 85
comptime STORY_PHONE_W = 760
comptime STORY_MAX_QUESTIONS = 10
comptime STORY_MAX_STEPS = 8  # chapters on the rail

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
comptime SP_STEP_BASE = 10  # + 0..7: jump to chapter k from the top rail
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
comptime SP_ACT_LOOK = 11  # the look around moved on, or ended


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
    """Height of the story rail: 2 compact rows on narrow/phone viewports, 1 slim row on laptop/desktop."""
    return STORY_RAIL_PHONE_H if win_w < STORY_PHONE_W else STORY_RAIL_H


struct StarterPanel(Copyable, Movable):
    var msg_base: Int
    var phase: Int
    var tables_landed: Int
    var refused: List[String]  # why a table of the story isn't there, in words (it stays in the panel: its questions need it)
    var inspector_open: Bool
    var tour_active: Bool
    var tour_step: Int
    var welcoming: Bool  # the welcome is up: step 0 waits behind it
    var looking: Int  # the look around's stop (-1: none)
    var look_most: Int  # how many of its stops this screen has room for (a phone shows no side panel: 1)
    var sql_open: Bool
    var asked_question: Int

    def __init__(out self, msg_base: Int):
        self.msg_base = msg_base
        self.phase = STORY_NONE
        self.tables_landed = 0
        self.refused = List[String]()
        self.inspector_open = False
        self.tour_active = False
        self.tour_step = 0
        self.welcoming = False
        self.looking = -1
        self.look_most = STORY_MAX_STEPS
        self.sql_open = False
        self.asked_question = -1

    def looks(self, starter: Starter) -> Int:
        """How many of the look around's stops this screen shows."""
        return min(len(starter.look), self.look_most)

    def fit(mut self, starter: Starter, most: Int):
        """The window changed: the look around has room for `most` stops. One past them goes back to the last that's left."""
        self.look_most = most
        if self.looking >= 0:
            self.looking = min(self.looking, self.looks(starter) - 1)

    def owns(self, message: Int) -> Bool:
        return self.msg_base <= message < self.msg_base + SP_MESSAGES

    def begin(mut self, starter: Starter):
        """Starts a starter's setup chain; a starter with a walkthrough opens on its welcome, its first step behind it."""
        self.phase = STORY_SHEET
        self.tables_landed = 0
        self.refused = List[String]()
        self.sql_open = False
        self.looking = -1
        self.welcoming = starter.has_tour() and starter.welcome.headline != ""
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
        self.welcoming = False
        self.looking = -1
        self.sql_open = False
        self.inspector_open = False

    def leave(mut self, starter: Starter):
        """The walkthrough ends (finished, skipped or never begun): the look around, if the story has one."""
        self.tour_active = False
        self.welcoming = False
        self.sql_open = False
        self.looking = 0 if self.looks(starter) > 0 else -1

    def close(mut self):
        """No walkthrough and no look around: the app opened something else."""
        self.tour_active = False
        self.welcoming = False
        self.looking = -1

    def chapters(self, starter: Starter) -> List[Int]:
        """Each chapter's first step: steps in a row with one label are a chapter."""
        var out = List[Int]()
        for k in range(len(starter.steps)):
            if (k == 0 or starter.steps[k].label != starter.steps[k - 1].label) and len(out) < STORY_MAX_STEPS:
                out.append(k)
        return out^

    def chapter(self, starter: Starter) -> Int:
        var firsts = self.chapters(starter)
        var at = 0
        for k in range(len(firsts)):
            if firsts[k] <= self.step(starter):
                at = k
        return at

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

    def focuses(self, starter: Starter, role: String) -> Bool:
        """True when the walkthrough's step lights `role`."""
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
        if self.looking >= 0 and (m == SP_NEXT or m == SP_BACK or m == SP_SKIP):
            var to = self.looking + (1 if m == SP_NEXT else -1)
            self.looking = -1 if m == SP_SKIP or to >= self.looks(starter) else max(to, 0)
            return SP_ACT_LOOK
        if m == SP_NEXT and starter.has_tour() and self.welcoming:
            self.welcoming = False
            return SP_ACT_STEP
        if m == SP_NEXT and starter.has_tour():
            if self.tour_step + 1 < len(starter.steps):
                self.tour_step += 1
                self.sql_open = False
                return SP_ACT_STEP
            self.leave(starter)
            return SP_ACT_EXPLORE
        if m == SP_BACK and starter.has_tour():
            if self.tour_step > 0:
                self.tour_step -= 1
                self.sql_open = False
                return SP_ACT_STEP
            return SP_ACT_NONE
        if SP_STEP_BASE <= m < SP_STEP_BASE + STORY_MAX_STEPS and starter.has_tour():
            var firsts = self.chapters(starter)
            var k = m - SP_STEP_BASE
            if k < len(firsts) and (firsts[k] != self.tour_step or self.welcoming):
                self.tour_step = firsts[k]
                self.tour_active = True
                self.welcoming = False
                self.looking = -1
                self.sql_open = False
                return SP_ACT_STEP
            return SP_ACT_NONE
        if m == SP_SKIP or m == SP_EXPLORE:
            self.leave(starter)
            return SP_ACT_SKIP if m == SP_SKIP else SP_ACT_EXPLORE
        if m == SP_RESTART and starter.has_tour():
            self.begin_tour(starter)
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
        """The inspector's Story section: the starter's questions with SQL + Run, and the walkthrough when it has one."""
        var parts = List[View]()
        parts.append(Text(starter.title, HEADLINE))
        if starter.lead != "":
            parts.append(Text(starter.lead, CAPTION))
        for why in self.refused:
            parts.append(Text(why, CAPTION).tone(TONE_WARN).tag("story-refused"))
        if starter.has_tour():
            parts.append(
                HStack(
                    Button("Start the walkthrough", self.msg_base + SP_RESTART, SUBTLE, icon="rotate-cw").tag("story-restart-tour"),
                    Spacer(),
                ).fill()
            )
        for k in range(min(len(starter.questions), STORY_MAX_QUESTIONS)):
            var one = List[View]()
            one.append(Text(starter.questions[k].question))
            if self.sql_open:
                one.append(Text(starter.questions[k].sql, CAPTION))
            one.append(HStack(Button("Run", self.msg_base + SP_RUN_BASE + k, SUBTLE, icon="play").tag("run-question-" + String(k + 1)), Spacer()).fill())
            parts.append(VStack(one^, spacing=6).fill().align(START).tag("question-" + String(k + 1)))
        if len(starter.questions) > 0:
            parts.append(HStack(Button("Hide the SQL" if self.sql_open else "Show the SQL", self.msg_base + SP_SQL_TOGGLE, SUBTLE, icon="terminal").tag("questions-sql"), Spacer()).fill())
        if starter.credit != "":
            parts.append(Text(starter.credit, CAPTION))
        var out = List[View]()
        out.append(VStack(parts^, spacing=14).fill().align(START).tag("questions"))
        return out^

    def rail_view(self, starter: Starter, public: Bool = False, sample_rows: Int = 0, win_w: Int = 1440, brand: String = "") -> View:
        """The walkthrough's chapters across the top: one 38 pt row, or 2 compact ones on a phone (`win_w < 760`)."""
        var firsts = self.chapters(starter)
        var here = self.chapter(starter)
        var badge = starter.public_note.replace("{rows}", grouped(sample_rows))
        if win_w < STORY_PHONE_W:
            var r1 = List[View]()
            for k in range(len(firsts)):
                var lbl = ("✓" if k < here else String(k + 1))
                r1.append(
                    Button(lbl, self.msg_base + SP_STEP_BASE + k, TOOL_INLINE_ON if k == here else SUBTLE)
                    .tag("tour-step-" + String(k + 1))
                    .tooltip(starter.steps[firsts[k]].label)
                )
            r1.append(Spacer())
            r1.append(Button("Skip", self.msg_base + SP_SKIP, SUBTLE, icon="close").tag("tour-skip"))
            var cur_lbl = starter.steps[firsts[here]].label if len(firsts) > 0 else starter.title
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
        for k in range(len(firsts)):
            row.append(
                Button(("✓ " if k < here else String(k + 1) + " · ") + starter.steps[firsts[k]].label, self.msg_base + SP_STEP_BASE + k, TOOL_INLINE_ON if k == here else SUBTLE)
                .tag("tour-step-" + String(k + 1))
                .tooltip("Chapter " + String(k + 1) + " of " + String(len(firsts)))
            )
        row.append(Spacer())
        if public and badge != "":
            row.append(Text(badge, CAPTION).tone(TONE_ACCENT).tag("sample-pill"))
        row.append(
            Button("Skip tour", self.msg_base + SP_SKIP, SUBTLE, icon="close")
            .tag("tour-skip")
            .tooltip("Leave the walkthrough and explore on your own")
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

    def stop(self, starter: Starter) -> Optional[TourStep]:
        """What the light is on now: the look around's stop, else the walkthrough's step (none at the welcome)."""
        if 0 <= self.looking < self.looks(starter):
            return starter.look[self.looking].copy()
        if self.tour_active and not self.welcoming and starter.has_tour():
            return starter.steps[self.step(starter)].copy()
        return None

    def showing(self, starter: Starter) -> Bool:
        return 0 <= self.looking < self.looks(starter) or (self.tour_active and starter.has_tour())

    def stop_view(self, starter: Starter, lit: List[String], wires: List[String], public: Bool = False, win_w: Int = 1440) -> View:
        """The welcome, the step or the look around's stop as a Spotlight on the views tagged `lit` (the app turns the
        stop's roles into its tags; `wires` too)."""
        var keep: List[String] = ["story-rail"]
        var narrow = win_w < STORY_PHONE_W
        var wide = win_w - 16 if narrow else 400
        if self.welcoming:
            return Spotlight(List[String](), self.welcome_card(starter, narrow), self.msg_base + SP_SKIP, width=min(wide, 520) if narrow else 540, title=starter.welcome.headline)
        var at = self.stop(starter)
        if not at:
            return VStack()
        var card = self.look_card(starter, at.value()) if self.looking >= 0 else self.step_card(starter, at.value(), public, narrow)
        return Spotlight(lit, card, self.msg_base + SP_SKIP, wires=wires, keep=keep, width=wide, title=at.value().headline)

    def welcome_card(self, starter: Starter, narrow: Bool) -> View:
        var go = Button(starter.welcome.cta, self.msg_base + SP_NEXT, PROMINENT, icon="play").tag("tour-begin")
        var free = Button(starter.welcome.skip, self.msg_base + SP_SKIP, SUBTLE).tag("tour-free")
        var ways = VStack(go^, free^, spacing=8).fill().align(STRETCH) if narrow else HStack(free^, Spacer(), go^, spacing=8).fill().align(CENTER)
        return Card(
            Text(starter.welcome.headline, TITLE).tag("tour-headline"),
            Text(starter.welcome.body, BODY).tag("tour-body"),
            Text(starter.credit, CAPTION),
            ways^,
            spacing=14,
        ).tag("tour-callout")

    def look_card(self, starter: Starter, stop: TourStep) -> View:
        var last = self.looking == self.looks(starter) - 1
        var ways = List[View]()
        if self.looking > 0:
            ways.append(Button("Back", self.msg_base + SP_BACK, SUBTLE, icon="back").tag("tour-back"))
        ways.append(Spacer())
        ways.append(Button(starter.look[len(starter.look) - 1].cta if last else stop.cta, self.msg_base + SP_NEXT, PROMINENT).tag("look-done" if last else "look-next"))
        return Card(
            HStack(Text("LOOK AROUND", CAPTION).tone(TONE_ACCENT), Spacer(), Text(String(self.looking + 1) + " of " + String(self.looks(starter)), CAPTION), spacing=8).fill().tag("tour-eyebrow"),
            Text(stop.headline, HEADLINE).tag("tour-headline"),
            Text(stop.body, BODY).tag("tour-body"),
            HStack(ways^, spacing=8).fill().align(CENTER),
            spacing=10,
        ).tag("tour-callout")

    def step_card(self, starter: Starter, step: TourStep, public: Bool, narrow: Bool) -> View:
        """A step's words, its figures, the SQL behind it and the way on. The last step ends the walkthrough: its main button
        explores; the story's link and (a public copy) the download are side roads over it."""
        var idx = self.step(starter)
        var last = idx == len(starter.steps) - 1
        var sql_text = self.step_sql(starter) if step.sql else String("")
        var parts = List[View]()
        parts.append(HStack(
            Text(step.label.upper(), CAPTION).tone(TONE_ACCENT), Spacer(),
            Text(String(idx + 1) + " of " + String(len(starter.steps)), CAPTION), spacing=8).fill().align(CENTER).tag("tour-eyebrow"))
        parts.append(Text(step.headline, HEADLINE).tag("tour-headline"))
        parts.append(Text(step.body, BODY).tag("tour-body"))
        if len(step.figures) > 0:
            var figures = List[View]()
            for f in step.figures:
                figures.append(self.figure_view(f))
            parts.append(VStack(figures^, spacing=10).align(STRETCH).fill().tag("tour-figures"))
        if sql_text != "":
            parts.append(HStack(Button("Hide SQL" if self.sql_open else "Show SQL", self.msg_base + SP_SQL_TOGGLE, SUBTLE, icon="terminal")
                                .tag("tour-sql-toggle").tooltip("The query behind this answer"), Spacer(), spacing=8).fill())
            if self.sql_open:
                parts.append(Text(sql_text, CAPTION).tag("tour-sql"))
        if last and (starter.link_url != "" or public and starter.download_url != ""):  # (the side roads, over the way on)
            var side = List[View]()
            if public and starter.download_url != "":
                side.append(Button(starter.download_label, self.msg_base + SP_DOWNLOAD, SUBTLE, icon="download").tag("tour-download"))
            if starter.link_url != "":
                side.append(Button(starter.link_label, self.msg_base + SP_LINK, SUBTLE, icon="play").tag("tour-link"))
            parts.append(VStack(side^, spacing=4).fill().align(START))
        var ways = List[View]()
        if idx > 0:
            ways.append(Button("Back", self.msg_base + SP_BACK, SUBTLE, icon="back").tag("tour-back"))
        ways.append(Spacer())
        ways.append(Button(step.cta, self.msg_base + SP_NEXT, PROMINENT, icon="chevron-right").tag("tour-explore" if last else "tour-next"))
        parts.append(HStack(ways^, spacing=8).fill().align(CENTER))
        return Card(parts^, spacing=10).tag("tour-callout")
