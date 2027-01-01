# mojoui.cardsql: a question in SQL over sheets, on the graphics card when their tables are there, and where it ran.
#
# The engine's AUTO uses the card only for a table it is given a copy of (omxcore's DeviceTable): a sheet holds one, and a
# question that isn't given it runs on the CPU however big the table is (D-12641).
#
#   var o = PlannerOptions(); o.job = ctl; o.device_tables = cards_of(sheets)
#   var a = ask_sql(catalog, text, o^)            # catalog: the sheets' frames (mojoui.tablecard.add_sheet)
#   "24 rows in 6.1 ms" + place_words(a.place, card_name(sheets))   # … on Tesla T4

from omxcore import Catalog, Table, sql, PlannerOptions, DeviceTable, GPU as MX_GPU, CPU as MX_CPU
from mojoui.gputurn import take_gpu_turn, give_gpu_turn
from mojoui.sheet import Sheet
from mojoui.sqlname import read_only_sql_refusal


struct SqlAnswer(Movable):
    """A question's answer, and where the engine says it ran."""

    var table: Table
    var place: Int

    def __init__(out self, var table: Table, place: Int):
        self.table = table^
        self.place = place

    def take_table(deinit self) -> Table:
        return self.table^


comptime ON_CPU = 0
comptime ON_CARD = 1
comptime ON_BOTH = 2  # (an inner question on the card, the last step on the CPU)
comptime ON_NEITHER = 3  # (EXPLAIN: the plan)


def place_words(place: Int, card: String) -> String:
    """Where an answer ran, after its time: " on Tesla T4", " on CPU", " on Tesla T4 and CPU"."""
    if place == ON_NEITHER:
        return ""
    return " on " + (card if place == ON_CARD else (card + " and CPU" if place == ON_BOTH else String("CPU")))


def cards_of(sheets: List[Sheet]) -> List[DeviceTable]:
    """The copies on the graphics card that questions over these sheets may use (Sheet.on_card)."""
    var out = List[DeviceTable]()
    for i in range(len(sheets)):
        var d = sheets[i].on_card()
        if d:
            out.append(d.value())
    return out^


def card_name(sheets: List[Sheet]) -> String:
    for i in range(len(sheets)):
        if sheets[i].device:
            return sheets[i].device_name
    return "the GPU"


def place_of(on_gpu: Bool, notes: List[String]) -> Int:
    """Where a question ran, from the engine's answer: the device it gives is the last step's alone, so the notes are read for
    the steps before it. Only the card when every step we know of ran there; the card and the CPU when one of them didn't."""
    var card = on_gpu
    var cpu = not on_gpu
    var steps = 0  # the questions inside it that ran by themselves (a WITH, a subquery) …
    var on_it = 0  # … and how many of them the engine counts on the card
    for note in notes:
        if note.startswith("device: "):
            card = card or note.startswith("device: GPU")
            cpu = cpu or note.startswith("device: CPU")
            for piece in note.split("; "):
                if " earlier step" in piece and piece.endswith(" on the GPU"):
                    card = True
                    try:
                        on_it = max(on_it, Int(String(piece).split(" ")[0]))
                    except:
                        pass
        elif note.startswith("step: ") and "nothing materialized" not in note:  # (one merged into the question that reads it isn't a step)
            steps += 1
        elif note.startswith("window: ") or note.startswith("asof_join: "):  # (the window's columns, and the rows an ASOF JOIN brings together: the CPU's work)
            cpu = True
    if not card:
        return ON_CPU
    return ON_BOTH if cpu or steps > on_it else ON_CARD


def ask_sql(mut catalog: Catalog, text: String, var o: PlannerOptions) raises -> SqlAnswer:
    """The answer of a read-only SQL question over the catalog, and where it ran. With `o.device_tables` (cards_of) the
    engine picks the card or the CPU; the card's turn is taken first (mojoui.gputurn). A card that is busy, full or gone is no
    reason for no answer: the CPU gives the same one (D-12641). Without a copy there, or without the turn, the CPU is asked
    by name: the engine's AUTO starts some joins on the card by itself, and nobody would catch one it has no memory for."""
    var refused = read_only_sql_refusal(text)
    if refused != "":
        raise Error(refused)
    var explained = String(text.strip()).upper().startswith("EXPLAIN")
    if len(o.device_tables) > 0:
        if take_gpu_turn(o.job, o.device == MX_GPU):
            try:
                var r = sql(catalog, text, o)
                give_gpu_turn()
                var place = place_of(r.device == MX_GPU, r.notes)
                return SqlAnswer(r.take_table(), ON_NEITHER if explained else place)
            except e:
                give_gpu_turn()
                if o.job.cancelled() or o.device == MX_GPU:
                    raise e^  # (a fault of the question itself is said again by the CPU)
        o.device_tables = List[DeviceTable]()
    if o.device != MX_GPU:
        o.device = MX_CPU
    var r = sql(catalog, text, o)
    return SqlAnswer(r.take_table(), ON_NEITHER if explained else place_of(r.device == MX_GPU, r.notes))
