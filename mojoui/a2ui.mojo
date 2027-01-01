# mojoui.a2ui: A2UI v1.0 surfaces drawn by mojoui's own components (goal 106 M3, D-10604, D-10623). A2UI
# (a2ui.org, github.com/a2ui-project/a2ui) is Google's declarative UI format for agents: an agent sends createSurface,
# updateComponents (a flat list of components that name their children by id), updateDataModel (JSON the components
# bind to with {"@path": "/a/b"}) and deleteSurface; the renderer sends the user's actions back as
# {"version": "1.0", "action": {...}}. Here every surface is translated into render_ui's JSON (mojoui.genui) and goes
# through the same catalog, validator and renderer as the agent's own UI: the 18 basic-catalog components each map onto
# catalogued components (docs/agui.md, "A2UI"), so nothing is drawn that the catalog couldn't draw.
#
#   var a2 = A2ui(base=40_000, canvas_base=3000)
#   var why = a2.apply(message_json)          # one agent-to-renderer message ("" applied; else why, and a2.errors has
#                                              # the spec's error message for the agent)
#   a2.view(k)                                 # surface k as native views (a2.live(k): not deleted, has a root)
#   var event = a2.handle(e)                   # an input edited the data model, or a button's action: the client event
#                                              # JSON ({"version":"1.0","action":{…}}; "" none)
#
# The basic catalog (BASIC_CATALOG) is spoken, and the app's own components (mojoui.genui.Catalog: composed and drawn)
# as an inline catalog (OWN_CATALOG, set_catalog) when the agent says it accepts inline catalogs (agent_capabilities):
# capabilities() then carries the catalog's definition. A surface or component naming any other catalog is refused with
# an error (the spec's rule: no fallback). Checks (@checks, or the older `checks`) are enforced (goal 106 C7): a failing
# check's message shows under its input (a caption in the warn tone) once the input holds something or was edited, and a
# Button whose checks fail is disabled (greyed on every host; pressing it sends nothing). Images from URLs are fetched
# only when the app allows it (allow_images: off by default, http/https only, a size cap, fetched and decoded off the UI
# thread, then drawn as genui's Picture); otherwise, and for Video and AudioPlayer, a labelled icon shows. Renderer
# functions the agent calls are refused.

from std.collections import Dict
from mojoui.json import Json, json_string, J_NULL, J_BOOL, J_NUMBER, J_STRING, J_ARRAY, J_OBJECT
from mojoui.jsonpatch import JDoc
from mojoui.genui import GenUi, MAX_CONTROLS, MAX_NODES, ACT_ACTION, ACT_STATE, ACT_NONE, TAG_KEY, Catalog, P_CHILDREN, prop_schema
from mojoui.datahub import NoData
from mojoui.album import Album
from mojoui.picture import Picture
from mojoui.webcache import CachedFetch, fetch_cached
from std.memory import ArcPointer
from std.os import getenv
from mojoui.devicefile import write_file
from mojoui import libc
from json.regex import Regex  # (vendor/json: I-Regexp, a Thompson NFA, no backtracking)
from mojoui.view import View, Text, VStack, CAPTION, HEADLINE, SPACE_S, START
from mojoui.feedback import Warning
from mojoui.app import Event
from mojoui.canvas import Surface
from mojoui.theme import Palette
from mojoui.text import Font
from mojoui.clock import wall_seconds
from mojoui.numformat import civil, two
from mojoui.utf8 import head

comptime A2UI_VERSION = "1.0"
comptime BASIC_CATALOG = "https://a2ui.org/specification/v1_0/catalogs/basic/catalog.json"
comptime ACTIVITY_SURFACE = "generative-ui-surface"  # CopilotKit 2.0's AG-UI activity type for an A2UI surface (D-10605)
comptime ACTIVITY_LEGACY = "a2ui-surface"  # @ag-ui/a2ui-middleware's (content {a2ui_operations: [...]})
comptime MAX_SURFACES = 24  # surfaces one A2ui shows (messages: base … base + MAX_SURFACES × MAX_CONTROLS)
comptime MAX_COMPONENTS = 400  # components a surface keeps
comptime MAX_ITEMS = 40  # a template's items shown
comptime MAX_NEST = 12  # A2UI components nested in one another (deeper: a placeholder)
comptime MAX_ERRORS = 32  # error messages waiting for the agent
comptime MAX_EVAL_DEPTH = 8  # functions and ${…} evaluated inside one another for one value (deeper: null, review round 1)
comptime MAX_EVALS = 256  # steps one value's evaluation may take in all (more: null): a self-referring template can't fan out
comptime MAX_INTERPOLATED = 16384  # bytes formatString writes (the rest is dropped)
comptime MAX_CHECKS = 16  # check rules read on one component
comptime OWN_CATALOG = "omxcode/app@1"  # the app's own components' catalogId, as an inline catalog (set_catalog may name another)
comptime CHECKABLE: List[String] = ["TextField", "CheckBox", "ChoicePicker", "Slider", "DateTimeInput"]
# images from URLs (allow_images, goal 106 C7)
comptime IMAGE_CAP = 4 * 1024 * 1024  # bytes one image may be, by default
comptime MAX_IMAGES = 24  # images one A2ui fetches (more show as their caption)
comptime IMAGE_AGENT = "omxcode-a2ui/0.1 (desktop app; a picture an agent's screen names)"  # (names the program, never the person)
comptime IMG_FETCHING = 0
comptime IMG_DECODING = 1
comptime IMG_READY = 2
comptime IMG_FAILED = 3

# what an input on screen writes back into the data model
comptime IN_TEXT = 0
comptime IN_NUMBER = 1  # a TextField of variant number: a number when it reads as one
comptime IN_BOOL = 2
comptime IN_ONE = 3  # a ChoicePicker of one value: the option's value, as a list of one
comptime IN_MANY = 4  # one option of a multiple-selection ChoicePicker: adds or removes values[0]
comptime IN_SLIDER = 5
comptime IN_DATE = 6  # a DateTimeInput's date (its time part kept)

comptime COMPONENTS: List[String] = ["Text", "Image", "Icon", "Video", "AudioPlayer", "Row", "Column", "List", "Card", "Tabs", "Modal",
                       "Divider", "Button", "TextField", "CheckBox", "ChoicePicker", "Slider", "DateTimeInput"]
comptime MONTHS: List[String] = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October",
                   "November", "December"]
comptime DAYS: List[String] = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]


def basic_component(name: String) -> Bool:
    for c in materialize[COMPONENTS]():
        if c == name:
            return True
    return False


def lucide_name(name: String) -> String:
    """A basic-catalog icon (Material's names) as the nearest of the hosts' Lucide icons (mojoui/hosts/static/icons)."""
    if name == "accountCircle" or name == "person":
        return "users"
    if name == "add":
        return "row-plus"
    if name == "arrowBack" or name == "skipPrevious":
        return "back"
    if name == "arrowForward" or name == "skipNext":
        return "chevron-right"
    if name == "attachFile" or name == "print":
        return "file"
    if name == "calendarToday":
        return "calendar"
    if name == "call" or name == "phone":
        return "phone"
    if name == "close":
        return "x"
    if name == "delete":
        return "trash-2"
    if name == "edit":
        return "rename"
    if name == "event":
        return "calendar-days"
    if name == "error":
        return "circle-alert"
    if name == "fastForward" or name == "play":
        return "play"
    if name == "favorite" or name == "favoriteOff":
        return "heart"
    if name == "folder":
        return "open"
    if name == "help" or name == "info":
        return "info"
    if name == "locationOn":
        return "map-pin"
    if name == "lockOpen":
        return "unlock"
    if name == "mail":
        return "file-text"
    if name == "menu":
        return "list"
    if name == "moreVert" or name == "moreHoriz":
        return "ellipsis"
    if name == "notifications" or name == "notificationsOff":
        return "bell"
    if name == "payment":
        return "wallet"
    if name == "photo":
        return "image"
    if name == "refresh":
        return "refresh-cw"
    if name == "rewind":
        return "rotate-ccw"
    if name == "send":
        return "arrow-up"
    if name == "shoppingCart":
        return "shopping-cart"
    if name == "star" or name == "starHalf" or name == "starOff":
        return "star"
    if name == "stop":
        return "square"
    if name == "visibility" or name == "visibilityOff":
        return "view"
    if name == "volumeUp" or name == "volumeDown":
        return "mic"
    if name == "volumeMute" or name == "volumeOff":
        return "mic-off"
    if name == "warning":
        return "triangle-alert"
    if (name == "camera" or name == "check" or name == "download" or name == "home" or name == "lock" or name == "pause"
            or name == "search" or name == "settings" or name == "share" or name == "upload"):
        return name
    return "circle"


def humanized(name: String) -> String:
    """`choose_plan`, `choose-plan` and `choosePlan` all read "Choose plan" (CopilotKit's humanize)."""
    var out = String("")
    var b = name.as_bytes()
    for i in range(len(b)):
        var c = b[i]
        if c == 95 or c == 45:  # _ -
            out += " "
            continue
        if c >= 65 and c <= 90 and i > 0 and b[i - 1] >= 97 and b[i - 1] <= 122:
            out += " "
        out += chr(Int(c) + 32) if (c >= 65 and c <= 90 and i > 0) else chr(Int(c))
    var t = String(out.strip())
    if t.byte_length() == 0:
        return t
    var first = t.as_bytes()[0]
    if first >= 97 and first <= 122:
        return chr(Int(first) - 32) + String(t[byte = 1 :])  # (ascii: its first byte is a to z)
    return t


def number_text(v: Float64) -> String:
    """A number as JavaScript's String(n) writes it for the usual cases: 10, 3.5, -0.25."""
    if abs(v) < 1e15 and v == Float64(Int(v)):  # (Int(v) only once it fits: inf and NaN never reach it)
        return String(Int(v))
    return String(v)


def fixed_text(v: Float64, decimals: Int, grouping: Bool) -> String:
    """`v` with exactly `decimals` places, thousands grouped with commas when asked: 1234.5, 2 → "1,234.50". A number
    too big for that many places in an Int64 (or inf, NaN) is written as number_text writes it (review round 1)."""
    var m = 1
    for _ in range(decimals):
        m *= 10
    if not (abs(v) * Float64(m) < 9.0e18):  # (2^63 ≈ 9.22e18; NaN fails the comparison too)
        return number_text(v)
    var scaled = Int(abs(v) * Float64(m) + 0.5)
    var whole = scaled // m
    var frac = scaled % m
    var digits = String(whole)
    if grouping:
        var g = String("")
        var b = digits.as_bytes()
        for i in range(len(b)):
            if i > 0 and (len(b) - i) % 3 == 0:
                g += ","
            g += chr(Int(b[i]))
        digits = g^
    var out = digits
    if decimals > 0:
        var f = String(frac)
        while f.byte_length() < decimals:
            var f_new = "0" + f
            f = f_new^
        out += "." + f
    return ("-" if v < 0 and scaled > 0 else "") + out


def json_text(v: String) -> String:
    """A JSON value as the words it shows: a string as is, a number as JavaScript writes it, true/false, null as ""."""
    try:
        var j = Json.parse(v)
        var k = j.kind(0)
        if k == J_STRING:
            return j.text(0)
        if k == J_NUMBER:
            return number_text(j.real(0))
        if k == J_BOOL:
            return "true" if j.flag(0) else "false"
        if k == J_NULL:
            return ""
        return v
    except:
        return v


def json_number(v: String) -> Float64:
    try:
        var j = Json.parse(v)
        if j.kind(0) == J_NUMBER:
            return j.real(0)
        if j.kind(0) == J_STRING:
            return atof(j.text(0))
        if j.kind(0) == J_BOOL:
            return 1.0 if j.flag(0) else 0.0
    except:
        pass
    return 0.0


def json_truthy(v: String) -> Bool:
    try:
        var j = Json.parse(v)
        var k = j.kind(0)
        if k == J_BOOL:
            return j.flag(0)
        if k == J_NUMBER:
            return j.real(0) != 0
        if k == J_STRING:
            return j.text(0).byte_length() > 0
        if k == J_ARRAY or k == J_OBJECT:
            return True
    except:
        pass
    return False


def json_bool(b: Bool) -> String:
    return "true" if b else "false"


def dyn_bool(v: String) -> Bool:
    """A resolved DynamicBoolean as the spec coerces it (a2ui_protocol.md, "DynamicBoolean and CheckRule Coercion"): a
    boolean as is; a ValidationResult (an object with a boolean `valid`) its `valid`; the strings "true"/"false" in any
    case; any other string false; a number true unless 0; null, other objects and arrays false."""
    try:
        var j = Json.parse(v)
        var k = j.kind(0)
        if k == J_BOOL:
            return j.flag(0)
        if k == J_NUMBER:
            return j.real(0) != 0
        if k == J_STRING:
            return j.text(0).lower() == "true"
        if k == J_OBJECT:
            var ok = j.get(0, "valid")
            return ok >= 0 and j.kind(ok) == J_BOOL and j.flag(ok)
    except:
        pass
    return False


comptime REGEX_MAX_PROGRAM = 2000  # A2UI's regex: compiled instructions at most (vendor/json allows 100,000)
comptime REGEX_MAX_STEPS = 2_000_000  # weight × text characters at most: the NFA's worst case per check


def regex_weight(re: Regex) -> Int:
    """The NFA's work per text character, at most: one step per instruction, plus one per range a character class scans
    (vendor/json tests a code point against a class's ranges one by one; review C2: a class of ~1,000 ranges repeated
    stayed under an instruction cap while costing ~1,000× per step)."""
    var w = 0
    for ref inst in re.prog:
        w += 1
        if inst.op == 2 or inst.op == 3:  # (CLASS, NCLASS: vendor/json's _OP_CLASS and _OP_NCLASS)
            w += Int(inst.b)
    return w
comptime REGEX_CACHE = 32  # compiled patterns kept per surface


def _escaped(p: String, at: Int) -> Bool:
    """Whether the byte at `at` is escaped: an odd run of backslashes right before it."""
    var b = p.as_bytes()
    var n = 0
    var k = at - 1
    while k >= 0 and b[k] == 0x5C:
        n += 1
        k -= 1
    return n % 2 == 1


def _alternatives(p: String) -> List[String]:
    """The pattern split at its top-level `|` (not inside a group or a class, not escaped)."""
    var out = List[String]()
    var b = p.as_bytes()
    var depth = 0
    var in_class = False
    var start = 0
    var i = 0
    while i < len(b):
        var c = b[i]
        if c == 0x5C:  # (\x: skip the escaped byte)
            i += 2
            continue
        if in_class:
            if c == 0x5D:
                in_class = False
        elif c == 0x5B:
            in_class = True
        elif c == 0x28:
            depth += 1
        elif c == 0x29:
            depth -= 1
        elif c == 0x7C and depth == 0:
            out.append(String(p[byte = start : i]))
            start = i + 1
        i += 1
    out.append(String(p[byte = start : len(b)]))
    return out^


def a2ui_regex_program(pattern: String) -> String:
    """A2UI's regex as one I-Regexp pattern matched against the whole text. A2UI's anchors (I-Regexp has none) belong
    to each top-level alternative: `^a|b$` is "starts with a, or ends with b". Per alternative, a leading `^` anchors
    the start and a trailing unescaped `$` (an odd run of backslashes before it escapes it: backslash-dollar is a dollar sign,
    two backslashes then a dollar a backslash at the end) anchors the end; an unanchored side matches anything, so no anchors at all means a
    match anywhere. Anchors inside a group stay as I-Regexp reads them: literal `^` and `$` characters (RFC 9485 has no anchors), so `(^a)` matches the text `^a`."""
    var out = String("")
    var alts = _alternatives(pattern)
    for i in range(len(alts)):
        var a = alts[i]
        var first = a.startswith("^")
        var last = a.byte_length() > (1 if first else 0) and a.endswith("$") and not _escaped(a, a.byte_length() - 1)
        var lo = 1 if first else 0
        var hi = a.byte_length() - (1 if last else 0)
        var core = String(a[byte = lo : max(lo, hi)])
        var body = ("(" + core + ")") if core.byte_length() > 0 else String("")
        out += ("|" if i > 0 else "") + ("" if first else "[\\s\\S]*") + body + ("" if last else "[\\s\\S]*")
    return out^


struct RegexCache(Movable):
    """Compiled A2UI patterns (and the ones refused), so a check isn't compiled again on every keystroke."""

    var patterns: List[String]
    var compiled: List[ArcPointer[Regex]]
    var refused: List[String]  # patterns that didn't compile or passed REGEX_MAX_PROGRAM
    var compiles: Int  # how many times a pattern was compiled (tests read it)

    def __init__(out self):
        self.patterns = List[String]()
        self.compiled = List[ArcPointer[Regex]]()
        self.refused = List[String]()
        self.compiles = 0

    def get(mut self, pattern: String) raises -> ArcPointer[Regex]:
        for i in range(len(self.patterns)):
            if self.patterns[i] == pattern:
                return self.compiled[i].copy()
        for ref r in self.refused:
            if r == pattern:
                raise Error("regex: refused before")
        self.compiles += 1
        try:
            var re = Regex.compile(a2ui_regex_program(pattern))
            var weight = regex_weight(re)
            if weight > REGEX_MAX_PROGRAM:
                raise Error("regex: compiles to a weight of " + String(weight) + " (instructions and class ranges), more than " + String(REGEX_MAX_PROGRAM))
            if len(self.patterns) >= REGEX_CACHE:
                _ = self.patterns.pop(0)
                _ = self.compiled.pop(0)
            self.patterns.append(pattern)
            self.compiled.append(ArcPointer(re^))
            return self.compiled[len(self.compiled) - 1].copy()
        except e:
            if len(self.refused) >= REGEX_CACHE:
                _ = self.refused.pop(0)
            self.refused.append(pattern)
            raise e^


def a2ui_regex(pattern: String, text: String, mut cache: RegexCache) raises -> Bool:
    """A2UI's `regex` (the text contains a match of the pattern, A2UI's anchors as a2ui_regex_program says) through
    vendor/json's I-Regexp engine (RFC 9485: no backreferences, no lookaround; a Thompson NFA). Bounded for a check run
    on the UI thread at every keystroke: patterns past 512 bytes, texts past 10,000, programs past REGEX_MAX_PROGRAM
    instructions and program × text past REGEX_MAX_STEPS are refused (raise: the check fails, as the spec's
    EXPRESSION_ERROR); compiled patterns are kept in `cache`."""
    if pattern.byte_length() > 512 or text.byte_length() > 10_000:
        raise Error("regex: pattern or text too long")
    var re = cache.get(pattern)
    if regex_weight(re[]) * max(1, text.byte_length()) > REGEX_MAX_STEPS:
        raise Error("regex: too much work for this text")
    return re[].full_match(text)


def a2ui_regex(pattern: String, text: String) raises -> Bool:
    """a2ui_regex with a cache of its own (tests; one-off checks)."""
    var cache = RegexCache()
    return a2ui_regex(pattern, text, cache)


def url_key(url: String) -> String:
    """A URL as a file name: its FNV-1a 64-bit hash in hex (the image cache's names)."""
    var h: UInt64 = 0xCBF29CE484222325
    for b in url.as_bytes():
        h = (h ^ UInt64(b)) * 0x100000001B3
    var hexd = String("0123456789abcdef")
    var out = String("")
    for i in range(16):
        var nib = Int((h >> UInt64(60 - 4 * i)) & 0xF)
        out += String(hexd[byte = nib : nib + 1])
    return out^


def image_dir() -> String:
    """Where fetched images are kept: $XDG_CACHE_HOME/omxcode/a2ui-images, else $HOME/.cache/omxcode/a2ui-images, else
    $TMPDIR/omxcode/a2ui-images (Android's app processes have no HOME); "" when there is none of them (fetching then
    stays off, with that reason: A2ui.allow_images)."""
    var base = getenv("XDG_CACHE_HOME")
    if not base.startswith("/"):
        var home = getenv("HOME")
        base = home + "/.cache" if home.startswith("/") and home != "/" else String("")
    if base == "":
        var tmp = getenv("TMPDIR")
        base = tmp if tmp.startswith("/") else String("")
    if base == "":
        return ""
    return (String(base[byte = 0 : base.byte_length() - 1]) if base.endswith("/") else base) + "/omxcode/a2ui-images"


def image_kind(body: Span[UInt8, _]) -> String:
    """A fetched picture's kind from its first bytes (its magic number), as a file extension the decoders know
    (mojoui.avmedia.is_still on the Mac): png, jpg, gif, webp, bmp, tif or heic; "" for anything else."""
    var n = len(body)
    if n >= 8 and body[0] == 0x89 and body[1] == 0x50 and body[2] == 0x4E and body[3] == 0x47:
        return "png"
    if n >= 3 and body[0] == 0xFF and body[1] == 0xD8 and body[2] == 0xFF:
        return "jpg"
    if n >= 6 and body[0] == 0x47 and body[1] == 0x49 and body[2] == 0x46 and body[3] == 0x38:
        return "gif"
    if n >= 12 and body[0] == 0x52 and body[1] == 0x49 and body[2] == 0x46 and body[3] == 0x46 and body[8] == 0x57 and body[9] == 0x45 and body[10] == 0x42 and body[11] == 0x50:
        return "webp"
    if n >= 14 and body[0] == 0x42 and body[1] == 0x4D:
        return "bmp"
    if n >= 4 and ((body[0] == 0x49 and body[1] == 0x49 and body[2] == 0x2A and body[3] == 0) or (body[0] == 0x4D and body[1] == 0x4D and body[2] == 0 and body[3] == 0x2A)):
        return "tif"
    if n >= 12 and body[4] == 0x66 and body[5] == 0x74 and body[6] == 0x79 and body[7] == 0x70:  # (ISO-BMFF "ftyp": HEIC/HEIF/AVIF brands)
        var brand = String(StringSlice(unsafe_from_utf8=body[8:12]))
        if brand == "heic" or brand == "heix" or brand == "mif1" or brand == "msf1" or brand == "hevc":
            return "heic"
    return ""


def checkable(name: String) -> Bool:
    for c in materialize[CHECKABLE]():
        if c == name:
            return True
    return False


def _digits(s: String, at: Int, n: Int) -> Int:
    """The n digits of s at byte `at` as a number (-1 when they aren't digits)."""
    var b = s.as_bytes()
    if at + n > len(b):
        return -1
    var v = 0
    for i in range(at, at + n):
        if b[i] < 48 or b[i] > 57:
            return -1
        v = v * 10 + Int(b[i]) - 48
    return v


def days_from_civil(y: Int, m: Int, d: Int) -> Int:
    """Days since 1970-01-01 of a civil date (Howard Hinnant's days_from_civil)."""
    var yy = y - (1 if m <= 2 else 0)
    var era = (yy if yy >= 0 else yy - 399) // 400
    var yoe = yy - era * 400
    var mp = m - 3 if m > 2 else m + 9
    var doy = (153 * mp + 2) // 5 + d - 1
    var doe = yoe * 365 + yoe // 4 - yoe // 100 + doy
    return era * 146097 + doe - 719468


def format_date(value: String, pattern: String) -> String:
    """An ISO 8601 date or date-time ("2026-02-02", "2026-02-02T15:17:00Z") through a Unicode TR35 pattern (the tokens the
    basic catalog lists: y M d E h H m s a, and 'quoted' words). The time is shown as written (no zone conversion).
    A value that isn't a date comes back as it was."""
    var y = _digits(value, 0, 4)
    var mo = _digits(value, 5, 2)
    var d = _digits(value, 8, 2)
    if y < 0 or mo < 1 or mo > 12 or d < 1 or d > 31:
        return value
    var hh = 0
    var mi = 0
    var ss = 0
    if value.byte_length() >= 16:
        hh = max(0, _digits(value, 11, 2))
        mi = max(0, _digits(value, 14, 2))
        if value.byte_length() >= 19:
            ss = max(0, _digits(value, 17, 2))
    var wd = (days_from_civil(y, mo, d) + 4) % 7
    if wd < 0:
        wd += 7
    var out = String("")
    var b = pattern.as_bytes()
    var i = 0
    while i < len(b):
        var c = b[i]
        if c >= 128:  # (a non-ASCII run: copied whole)
            var j0 = i
            while i < len(b) and b[i] >= 128:
                i += 1
            out += String(pattern[byte = j0:i])
            continue
        if c == 39:  # 'literal'
            var j = i + 1
            while j < len(b) and b[j] != 39:
                j += 1
            out += String(pattern[byte = i + 1 : j]) if j > i + 1 else String("'")
            i = j + 1
            continue
        var n = 1
        while i + n < len(b) and b[i + n] == c:
            n += 1
        var ch = chr(Int(c))
        if ch == "y" or ch == "Y":
            out += two(y % 100) if n == 2 else String(y)
        elif ch == "M" or ch == "L":
            if n >= 4:
                out += materialize[MONTHS]()[mo - 1]
            elif n == 3:
                out += head(materialize[MONTHS]()[mo - 1], 3)
            elif n == 2:
                out += two(mo)
            else:
                out += String(mo)
        elif ch == "d":
            out += two(d) if n >= 2 else String(d)
        elif ch == "E":
            out += materialize[DAYS]()[wd] if n >= 4 else head(materialize[DAYS]()[wd], 3)
        elif ch == "h":
            var h12 = hh % 12
            if h12 == 0:
                h12 = 12
            out += two(h12) if n >= 2 else String(h12)
        elif ch == "H":
            out += two(hh) if n >= 2 else String(hh)
        elif ch == "m":
            out += two(mi)
        elif ch == "s":
            out += two(ss)
        elif ch == "a":
            out += "AM" if hh < 12 else "PM"
        else:
            for _ in range(n):
                out += ch
        i += n
    return out^


def iso_now() -> String:
    """Now in UTC as ISO 8601 with milliseconds: "2026-12-08T09:30:00.250Z" (a client event's timestamp)."""
    var t = wall_seconds()
    var secs = Int(t)
    var ms = Int((t - Float64(secs)) * 1000.0)
    var days = secs // 86400
    var rem = secs - days * 86400
    var ymd = civil(days)
    var msx = String(ms)
    while msx.byte_length() < 3:
        var msx_new = "0" + msx
        msx = msx_new^
    return (String(ymd[0]) + "-" + two(ymd[1]) + "-" + two(ymd[2]) + "T" + two(rem // 3600) + ":" + two((rem % 3600) // 60)
            + ":" + two(rem % 60) + "." + msx + "Z")


def currency_symbol(code: String) -> String:
    if code == "USD":
        return "$"
    if code == "EUR":
        return "€"
    if code == "GBP":
        return "£"
    if code == "JPY" or code == "CNY":
        return "¥"
    if code == "INR":
        return "₹"
    return code + " "


def _key(j: Json, n: Int, bare: String) -> Int:
    """A component's envelope key in either spelling (D-10604): "@accessibility" (the spec now) or "accessibility"
    (October's v1.0, which CopilotKit 2.0 follows)."""
    var at = j.get(n, "@" + bare)
    return at if at >= 0 else j.get(n, bare)


struct Input(Copyable, Movable):
    """One input on a surface: where its edits go in the data model, and how."""

    var path: String  # the data model's pointer ("": the value was a literal; an edit stays on screen until a render)
    var kind: Int  # IN_*
    var values: List[String]  # IN_ONE: the options' values, in order; IN_MANY: the one option's value
    var labels: List[String]  # IN_ONE: what each option shows (genui's options)
    var rest: String  # IN_DATE: the value's time part after its date ("T15:17:00Z"), kept on an edit
    var who: String  # the A2UI component's tag (an edit marks it touched: its checks' message may show)

    def __init__(out self, path: String, kind: Int, var values: List[String], var labels: List[String], rest: String, who: String = ""):
        self.path = path
        self.kind = kind
        self.values = values^
        self.labels = labels^
        self.rest = rest
        self.who = who


@fieldwise_init
struct Act(Copyable, Movable):
    """A button's action on screen: its component, and the template item it sits in."""

    var comp: String
    var scope: String  # the item's pointer ("" outside a template)
    var index: Int  # the item's position (-1)
    var disabled: Bool  # its @checks fail: it sends nothing (goal 106 C7)


struct A2Surface(Copyable, Movable):
    """One surface: its components by id, its data model, and the render_ui JSON it last became."""

    var id: String
    var catalog: String
    var send_data: Bool  # createSurface's sendDataModel: the data model goes with every message to the agent
    var via: String  # the AG-UI activity type it came by ("" raw A2UI)
    var after: Int  # a chat shows it after this many messages
    var order: List[String]  # component ids, first sent first
    var comps: Dict[String, String]  # id → the component as sent (JSON)
    var data: JDoc  # the data model
    var shown_state: JDoc  # what the inputs show (genui's state: /v/i<k>)
    var inputs: List[Input]
    var acts: List[Act]
    var deleted: Bool
    var problem: String  # why it can't be shown ("" it can)
    var shown: Int  # A2UI components on screen at the last render
    var most: Int  # the most ever on screen at once
    var slot: Int  # its messages: base + slot × MAX_CONTROLS
    var ui_json: String  # render_ui's JSON it last became
    var cycle: String  # a component found inside itself while translating ("" none)
    var touched: Dict[String, Bool]  # inputs the person edited (their tags): a failing check's message shows
    var at_tag: String  # the component being translated (its inputs carry it)
    var fetch: Bool  # images may be fetched (A2ui.allow_images), set before each translate
    var pics: Dict[String, String]  # an image URL → its album name ("" on its way, "-" failed), set before each translate
    var wants: List[String]  # image URLs this translate met that nobody asked for yet (A2ui fetches them)
    var kit: Catalog  # the app's own components (the inline catalog), set before each translate
    var own_id: String  # their catalogId ("" when the inline catalog isn't spoken)
    var regexes: ArcPointer[RegexCache]  # compiled `regex` patterns (shared by copies: a cache)

    def __init__(out self, id: String, catalog: String, slot: Int):
        self.id = id
        self.catalog = catalog
        self.send_data = False
        self.via = ""
        self.after = 0
        self.order = List[String]()
        self.comps = Dict[String, String]()
        self.data = JDoc()
        try:
            self.data = JDoc.parse("{}")
        except:
            pass
        self.shown_state = JDoc()
        self.inputs = List[Input]()
        self.acts = List[Act]()
        self.deleted = False
        self.problem = ""
        self.shown = 0
        self.most = 0
        self.slot = slot
        self.ui_json = ""
        self.cycle = ""
        self.touched = Dict[String, Bool]()
        self.at_tag = ""
        self.fetch = False
        self.pics = Dict[String, String]()
        self.wants = List[String]()
        self.kit = Catalog()
        self.own_id = ""
        self.regexes = ArcPointer(RegexCache())

    # ---- reading the data model ----

    def pointer(self, p: String, scope: String) -> String:
        """A binding's path as an absolute JSON pointer: "/a/b" as is, "name" inside a template's item, "/" the root."""
        if p == "/" or p == "":
            return scope
        if p.startswith("/"):
            return p
        return scope + "/" + p

    def at(self, pointer: String) -> String:
        """The data model's value at `pointer` as JSON ("null" when absent)."""
        var n = self.data.find(pointer)
        return self.data.dump(n) if n >= 0 else String("null")

    def value(self, j: Json, n: Int, scope: String, index: Int) -> String:
        """A Dynamic* value resolved to JSON: a literal, {"@path": …} read from the data model, or {"@call": …} run.
        Functions may nest (formatString's ${…} may name a path whose text is itself a template): past MAX_EVAL_DEPTH
        levels or MAX_EVALS steps the inner value is null, so data an agent writes can't recurse without end."""
        var budget = MAX_EVALS
        return self._value(j, n, scope, index, 0, budget)

    def _value(self, j: Json, n: Int, scope: String, index: Int, depth: Int, mut budget: Int) -> String:
        if n < 0 or depth > MAX_EVAL_DEPTH or budget <= 0:
            return "null"
        budget -= 1
        if j.kind(n) == J_OBJECT:
            var p = j.get(n, "@path")
            if p >= 0 and j.kind(p) == J_STRING:
                return self.at(self.pointer(j.text(p), scope))
            var c = j.get(n, "@call")
            if c >= 0 and j.kind(c) == J_STRING:
                return self._call(j, n, scope, index, depth + 1, budget)
        return j.dump(n)

    def text(self, j: Json, n: Int, scope: String, index: Int) -> String:
        return json_text(self.value(j, n, scope, index))

    def bound(self, j: Json, n: Int, scope: String) -> String:
        """The pointer a two-way input writes to ("" when its value is a literal or a function's)."""
        if n >= 0 and j.kind(n) == J_OBJECT:
            var p = j.get(n, "@path")
            if p >= 0 and j.kind(p) == J_STRING:
                return self.pointer(j.text(p), scope)
        return ""

    # ---- the basic catalog's functions ----

    def _call(self, j: Json, n: Int, scope: String, index: Int, depth: Int, mut budget: Int) -> String:
        var name = j.text(j.get(n, "@call"))
        if name == "@index":
            return String(index) if index >= 0 else String("null")
        var cat = j.get(n, "catalogId")
        if cat >= 0 and j.text(cat) != BASIC_CATALOG:
            return "null"
        var args = Dict[String, String]()
        var a = j.get(n, "args")
        for i in range(j.size(a)):
            var key = j.key(a, i)
            var v = j.at(a, i)
            if key == "values" and j.kind(v) == J_ARRAY:  # (and / or: a list of dynamic values)
                var list = String("[")
                for k in range(j.size(v)):
                    list += ("," if k > 0 else "") + self._value(j, j.at(v, k), scope, index, depth, budget)
                args[key] = list + "]"
            elif name == "formatString" and key == "value" and j.kind(v) == J_STRING:
                args[key] = j.dump(v)  # (the template itself: interpolated below, not resolved first)
            else:
                args[key] = self._value(j, v, scope, index, depth, budget)
        return self._run(name, args, scope, index, depth, budget)

    def _run(self, name: String, args: Dict[String, String], scope: String, index: Int, depth: Int, mut budget: Int) -> String:
        """A basic-catalog function on resolved arguments (JSON texts) → its result as JSON ("null": unknown or can't)."""
        var v = args.get("value", "null")
        if name == "formatString":
            return json_string(self._interpolate(json_text(v), scope, index, depth + 1, budget))
        if name == "formatNumber" or name == "formatCurrency":
            var x = json_number(v)
            var grouping = json_truthy(args.get("grouping", "true"))
            var code = json_text(args.get("currency", "\"USD\""))
            var dflt = 2 if name == "formatCurrency" and code != "JPY" else -1
            var dn = json_number(args.get("decimals", String(dflt)))
            var d = dflt if dn != dn else Int(max(-1.0, min(dn, 10.0)))  # (an agent's number: NaN or 1e300 never reaches Int: review round 2)
            var shown = String("")
            if d >= 0:
                shown = fixed_text(x, min(d, 10), grouping)
            else:  # (as Intl does by default: up to three places, no trailing zeros)
                shown = fixed_text(x, 3, grouping)
                if shown.find(".").or_else(-1) >= 0 and shown.find("e").or_else(-1) < 0 and shown.find("E").or_else(-1) < 0:  # (never an exponent's zeros: 1.5e+20)
                    while shown.endswith("0"):
                        var shorter = String(shown[byte = 0 : shown.byte_length() - 1])
                        shown = shorter^
                    if shown.endswith("."):
                        var shorter = String(shown[byte = 0 : shown.byte_length() - 1])
                        shown = shorter^
            if name == "formatCurrency":
                var neg = shown.startswith("-")
                var body = String(shown[byte = 1 :]) if neg else shown
                shown = ("-" if neg else "") + currency_symbol(code) + body
            return json_string(shown)
        if name == "formatDate":
            return json_string(format_date(json_text(v), json_text(args.get("format", "\"yyyy-MM-dd\""))))
        if name == "pluralize":
            var x = json_number(v)
            if x == 0 and "zero" in args:
                return args.get("zero", "null")
            if x == 1 and "one" in args:
                return args.get("one", "null")
            if x == 2 and "two" in args:
                return args.get("two", "null")
            return args.get("other", "null")
        if name == "required":
            var t = v.copy()
            return json_bool(t != "null" and t != "\"\"" and t != "[]")
        if name == "email":
            var s = json_text(v)
            var at = s.find("@").or_else(-1)
            var ok = at > 0 and s.find("@", at + 1).or_else(-1) < 0 and s.find(" ").or_else(-1) < 0 and s.find(".", at).or_else(-1) > at + 1 and not s.endswith(".")
            return json_bool(ok)
        if name == "length":
            var s = json_text(v)
            var c = 0
            for _ in s.codepoints():
                c += 1
            var ok = True
            if "min" in args:
                ok = ok and Float64(c) >= json_number(args.get("min", "0"))
            if "max" in args:
                ok = ok and Float64(c) <= json_number(args.get("max", "0"))
            return json_bool(ok)
        if name == "numeric":
            var ok = True
            try:
                var j = Json.parse(v)
                if j.kind(0) == J_STRING:
                    _ = atof(j.text(0))
                elif j.kind(0) != J_NUMBER:
                    ok = False
            except:
                ok = False
            var x = json_number(v)
            if ok and "min" in args:
                ok = x >= json_number(args.get("min", "0"))
            if ok and "max" in args:
                ok = x <= json_number(args.get("max", "0"))
            return json_bool(ok)
        if name == "and" or name == "or":
            var all = name == "and"
            try:
                var j = Json.parse(args.get("values", "[]"))
                for i in range(j.size(0)):
                    var t = dyn_bool(j.dump(j.at(0, i)))
                    if name == "and" and not t:
                        all = False
                    if name == "or" and t:
                        all = True
            except:
                pass
            return json_bool(all)
        if name == "not":
            return json_bool(not dyn_bool(v))
        if name == "regex":
            try:
                return json_bool(a2ui_regex(json_text(args.get("pattern", "\"\"")), json_text(v), self.regexes[]))
            except:
                return "null"  # (a pattern I-Regexp can't read: the check fails, as the spec's EXPRESSION_ERROR)
        return "null"  # (openUrl: only from an action, never run)

    def _interpolate(self, template: String, scope: String, index: Int, depth: Int, mut budget: Int) -> String:
        """formatString's ${…}: a path (${/a/b}, ${name} in a template's item) or a function (${formatNumber(value: ${/n})}),
        nested; \\${ is a literal "${". At most MAX_INTERPOLATED bytes; past the depth or the step budget, ""."""
        var out = String("")
        if depth > MAX_EVAL_DEPTH or budget <= 0:
            return out^
        budget -= 1
        var b = template.as_bytes()
        var i = 0
        while i < len(b) and out.byte_length() <= MAX_INTERPOLATED:
            if b[i] == 92 and i + 2 < len(b) and b[i + 1] == 36 and b[i + 2] == 123:  # \${
                out += "${"
                i += 3
                continue
            if b[i] == 36 and i + 1 < len(b) and b[i + 1] == 123:  # ${
                var braces = 1  # (not `depth`: that is the recursion depth, MAX_EVAL_DEPTH's bound: review round 2)
                var j = i + 2
                while j < len(b) and braces > 0:
                    if b[j] == 36 and j + 1 < len(b) and b[j + 1] == 123:
                        braces += 1
                        j += 2
                        continue
                    if b[j] == 125:
                        braces -= 1
                        if braces == 0:
                            break
                    j += 1
                out += json_text(self._expression(String(template[byte = i + 2 : j]), scope, index, depth + 1, budget))
                i = j + 1
                continue
            var start = i
            while i < len(b) and not (b[i] == 36 or b[i] == 92):
                i += 1
            if i == start:
                out += chr(Int(b[i]))
                i += 1
            else:
                out += String(template[byte = start:i])
        return out^

    def _expression(self, e: String, scope: String, index: Int, depth: Int, mut budget: Int) -> String:
        """One ${…}'s inside → JSON: a function call `name(key: value, …)` or a path."""
        if depth > MAX_EVAL_DEPTH or budget <= 0:
            return "null"
        budget -= 1
        var s = String(e.strip())
        if s.startswith("${") and s.endswith("}"):
            return self._expression(String(s[byte = 2 : s.byte_length() - 1]), scope, index, depth + 1, budget)
        var open = s.find("(").or_else(-1)
        if open > 0 and s.endswith(")"):
            var name = String(s[byte = 0:open])
            var inside = String(s[byte = open + 1 : s.byte_length() - 1])
            var args = Dict[String, String]()
            var nesting = 0  # (brackets open in the arguments; not `depth`, the recursion depth: review round 2)
            var start = 0
            var ib = inside.as_bytes()
            for k in range(len(ib) + 1):
                var at_end = k == len(ib)
                if not at_end:
                    if ib[k] == 123 or ib[k] == 40:
                        nesting += 1
                    elif ib[k] == 125 or ib[k] == 41:
                        nesting -= 1
                if at_end or (ib[k] == 44 and nesting == 0):
                    var part = String(inside[byte = start:k].strip())
                    start = k + 1
                    var colon = part.find(":").or_else(-1)
                    if colon <= 0:
                        continue
                    var key = String(part[byte = 0:colon].strip())
                    var raw = String(part[byte = colon + 1 :].strip())
                    args[key] = self._literal_or_path(raw, scope, index, depth + 1, budget)
            if name == "formatString" and "value" in args:
                return json_string(self._interpolate(json_text(args.get("value", "\"\"")), scope, index, depth + 1, budget))
            return self._run(name, args, scope, index, depth, budget)
        if s == "@index":
            return String(index) if index >= 0 else String("null")
        return self.at(self.pointer(s, scope))

    def _literal_or_path(self, raw: String, scope: String, index: Int, depth: Int, mut budget: Int) -> String:
        if raw.startswith("${"):
            return self._expression(raw, scope, index, depth, budget)
        if raw.byte_length() > 1 and ((raw.startswith("'") and raw.endswith("'")) or (raw.startswith("\"") and raw.endswith("\""))):
            return json_string(String(raw[byte = 1 : raw.byte_length() - 1]))
        if raw == "true" or raw == "false" or raw == "null":
            return raw
        try:
            var x = atof(raw)
            return number_text(x)
        except:
            pass
        return self.at(self.pointer(raw, scope))

    # ---- translating into render_ui's JSON ----

    def translate(mut self) -> String:
        """The surface as render_ui's arguments ({"ui": …}) built from catalog components; its inputs and actions noted."""
        self.inputs = List[Input]()
        self.acts = List[Act]()
        self.shown = 0
        self.cycle = ""
        self.wants = List[String]()
        var view = String("{")
        var stack = List[String]()
        var ui = self.node("root", "", -1, stack, view)
        try:
            self.shown_state = JDoc.parse('{"v":' + view + "}}")
        except:
            self.shown_state = JDoc()
        return '{"ui":' + ui + "}"

    def tag(self, id: String, index: Int) -> String:
        return "a2ui:" + self.id + ":" + id + ((":" + String(index)) if index >= 0 else String(""))

    def node(mut self, id: String, scope: String, index: Int, mut stack: List[String], mut view: String) -> String:
        var tag = self.tag(id, index)
        if id not in self.comps or len(stack) >= MAX_NEST:  # (a child not sent yet: a placeholder, as the spec says)
            return '{"component":"Skeleton","lines":1,"$tag":' + json_string(tag) + "}"
        for ref s in stack:
            if s == id:
                self.cycle = id
                return '{"component":"Text","text":"","$tag":' + json_string(tag) + "}"
        var j: Json
        try:
            j = Json.parse(self.comps.get(id, "{}"))
        except:
            return '{"component":"Skeleton","lines":1,"$tag":' + json_string(tag) + "}"
        stack.append(id)
        var out = self.component(j, id, tag, scope, index, stack, view)
        _ = stack.pop()
        self.shown += 1
        if checkable(j.text(j.get(0, "component"))) and not self.is_own(j):
            var failed = self.failing(j, scope, index)
            if failed[0] and failed[1].byte_length() > 0 and self.shows_checks(j, tag, scope, index):
                out = ('{"component":"VStack","gap":"xs","children":[' + out + ',{"component":"Text","text":' + json_string(_cut(failed[1], 300))
                       + ',"style":"caption","tone":"warn","$tag":' + json_string(tag + ":check") + "}]}")
        return out^

    # ---- checks (@checks, goal 106 C7) ----

    def failing(self, j: Json, scope: String, index: Int) -> Tuple[Bool, String]:
        """Whether one of the component's check rules fails, and the first failing rule's message (the ValidationResult's
        own message when the condition gave one, else the rule's; "" when neither says)."""
        var list = _key(j, 0, "checks")
        if list < 0 or j.kind(list) != J_ARRAY:
            return (False, String(""))
        for i in range(min(j.size(list), MAX_CHECKS)):
            var rule = j.at(list, i)
            var cond = j.get(rule, "condition")
            if cond < 0:
                continue
            var v = self.value(j, cond, scope, index)
            if dyn_bool(v):
                continue
            var said = j.text(j.get(rule, "message"))
            try:
                var r = Json.parse(v)
                if r.kind(0) == J_OBJECT and r.kind(r.get(0, "message")) == J_STRING and r.text(r.get(0, "message")).byte_length() > 0:
                    said = r.text(r.get(0, "message"))
            except:
                pass
            return (True, said)
        return (False, String(""))

    def shows_checks(self, j: Json, tag: String, scope: String, index: Int) -> Bool:
        """A failing check's message shows once the person edited the input, or once its value holds something (an
        empty form doesn't open on a column of errors)."""
        if self.touched.get(tag, False):
            return True
        var v = self.value(j, j.get(0, "value"), scope, index)
        return v != "null" and v != "\"\"" and v != "[]" and v != "false"

    def catalog_of(self, j: Json) -> String:
        """The catalog a component resolves against: its own @catalogId, else its surface's (the spec's order)."""
        var c = _key(j, 0, "catalogId")
        return j.text(c) if c >= 0 else self.catalog

    def is_own(self, j: Json) -> Bool:
        return self.own_id.byte_length() > 0 and self.catalog_of(j) == self.own_id

    def own(mut self, j: Json, name: String, t: String, scope: String, index: Int, mut stack: List[String], mut view: String) -> String:
        """One of the app's own components (the inline catalog) as render_ui's node: each prop its Spec declares, its
        value resolved ({"@path"} and {"@call"} too), a children prop's ChildList translated; genui then checks it
        against the Spec as it checks render_ui's."""
        var at = self.kit.at(name)
        if at < 0:
            return '{"component":"Skeleton","lines":1' + t
        var spec = self.kit.data[].specs[at].copy()
        var out = String('{"component":') + json_string(name)
        for ref p in spec.props:
            var pn = j.get(0, p.name)
            if pn < 0:
                continue
            if p.kind == P_CHILDREN:
                var items = self.kids(j, p.name, scope, index, stack, view)
                var body = String("")
                for i in range(min(len(items), 50)):
                    body += ("," if i > 0 else "") + items[i]
                out += "," + json_string(p.name) + ":[" + body + "]"
            else:
                out += "," + json_string(p.name) + ":" + self.value(j, pn, scope, index)
        return out + t

    def kids(mut self, j: Json, key: String, scope: String, index: Int, mut stack: List[String], mut view: String) -> List[String]:
        """A ChildList's components: ids in order, or a template {componentId, path} repeated for each item of a list."""
        var out = List[String]()
        var ch = j.get(0, key)
        if j.kind(ch) == J_ARRAY:
            for i in range(j.size(ch)):
                if j.kind(j.at(ch, i)) == J_STRING:
                    out.append(self.node(j.text(j.at(ch, i)), scope, index, stack, view))
        elif j.kind(ch) == J_OBJECT:
            var tpl = j.text(j.get(ch, "componentId"))
            var base = self.pointer(j.text(j.get(ch, "path")), scope)
            var list = self.data.find(base)
            if list >= 0 and (self.data.kinds[list] == J_ARRAY or self.data.kinds[list] == J_OBJECT):
                var n = min(len(self.data.kids[list]), MAX_ITEMS)
                for i in range(n):
                    var item = base + "/" + (String(i) if self.data.kinds[list] == J_ARRAY else self.data.keys[list][i])
                    out.append(self.node(tpl, item, i, stack, view))
        return out^

    def child(mut self, j: Json, key: String, scope: String, index: Int, mut stack: List[String], mut view: String) -> String:
        var c = j.get(0, key)
        if j.kind(c) != J_STRING:
            return ""
        return self.node(j.text(c), scope, index, stack, view)

    def first_text(self, id: String, scope: String, index: Int, depth: Int = 0) -> String:
        """The words a button's child shows: the first Text in it (a Row of an Icon and a Text: the Text)."""
        if depth > 6 or id not in self.comps:
            return ""
        try:
            var j = Json.parse(self.comps.get(id, "{}"))
            var name = j.text(j.get(0, "component"))
            if name == "Text":
                return self.text(j, j.get(0, "text"), scope, index)
            if name == "Icon":
                return ""
            var c = j.get(0, "child")
            if j.kind(c) == J_STRING:
                return self.first_text(j.text(c), scope, index, depth + 1)
            var ch = j.get(0, "children")
            for i in range(j.size(ch)):
                var t = self.first_text(j.text(j.at(ch, i)), scope, index, depth + 1)
                if t.byte_length() > 0:
                    return t
        except:
            pass
        return ""

    def first_icon(self, id: String, depth: Int = 0) -> String:
        if depth > 6 or id not in self.comps:
            return ""
        try:
            var j = Json.parse(self.comps.get(id, "{}"))
            var name = j.text(j.get(0, "component"))
            if name == "Icon":
                return lucide_name(j.text(j.get(0, "name")))
            var c = j.get(0, "child")
            if j.kind(c) == J_STRING:
                return self.first_icon(j.text(c), depth + 1)
            var ch = j.get(0, "children")
            for i in range(j.size(ch)):
                var t = self.first_icon(j.text(j.at(ch, i)), depth + 1)
                if t.byte_length() > 0:
                    return t
        except:
            pass
        return ""

    def input(mut self, var one: Input, value_json: String, mut view: String) -> String:
        """A new input whose screen value is `value_json`; its genui bind pointer."""
        var k = len(self.inputs)
        one.who = self.at_tag
        self.inputs.append(one^)
        view += ("," if k > 0 else "") + '"i' + String(k) + '":' + value_json
        return "/v/i" + String(k)

    def component(mut self, j: Json, id: String, tag: String, scope: String, index: Int, mut stack: List[String], mut view: String) -> String:
        var name = j.text(j.get(0, "component"))
        var t = ',"$tag":' + json_string(tag) + "}"
        self.at_tag = tag
        if self.is_own(j):
            return self.own(j, name, t, scope, index, stack, view)
        if name == "Text":
            var words = self.text(j, j.get(0, "text"), scope, index)
            var caption = j.text(j.get(0, "variant")) == "caption"
            var hashes = 0
            var wb = words.as_bytes()
            while hashes < len(wb) and wb[hashes] == 35:
                hashes += 1
            if hashes > 0 and hashes <= 6 and hashes < len(wb) and wb[hashes] == 32 and words.find("\n").or_else(-1) < 0:
                var head = String(words[byte = hashes + 1 :].strip())
                return '{"component":"Text","text":' + json_string(_cut(head, 2000)) + ',"style":"' + ("title" if hashes <= 2 else "headline") + '"' + t
            if (words.find("**").or_else(-1) >= 0 or words.find("__").or_else(-1) >= 0 or words.find("`").or_else(-1) >= 0 or words.find("\n").or_else(-1) >= 0
                    or words.startswith("- ") or words.startswith("* ") or words.byte_length() > 2000) and not caption:
                return '{"component":"Markdown","text":' + json_string(_cut(words, 8000)) + t
            return '{"component":"Text","text":' + json_string(_cut(words, 2000)) + (',"style":"caption"' if caption else String("")) + t
        if name == "Row" or name == "List" or name == "Column":
            var row = name == "Row" or (name == "List" and j.text(j.get(0, "direction")) == "horizontal")
            var items = self.kids(j, "children", scope, index, stack, view)
            var justify = j.text(j.get(0, "justify"))
            var parts = List[String]()
            var spacer = String('{"component":"Spacer"}')
            if row and (justify == "end" or justify == "center" or justify == "spaceAround" or justify == "spaceEvenly"):
                parts.append(spacer)
            for i in range(len(items)):
                if row and i > 0 and (justify == "spaceBetween" or justify == "spaceAround" or justify == "spaceEvenly"):
                    parts.append(spacer)
                parts.append(items[i])
            if row and (justify == "center" or justify == "spaceAround" or justify == "spaceEvenly"):
                parts.append(spacer)
            var body = String("")
            for i in range(min(len(parts), 50)):
                body += ("," if i > 0 else "") + parts[i]
            return '{"component":"' + ("HStack" if row else "VStack") + '","children":[' + body + "]" + t
        if name == "Card":
            var inner = self.child(j, "child", scope, index, stack, view)
            return '{"component":"Card","children":[' + inner + "]" + t
        if name == "Divider":
            return '{"component":"Divider"' + (',"axis":"vertical"' if j.text(j.get(0, "axis")) == "vertical" else String("")) + t
        if name == "Icon":
            var nv = j.get(0, "name")
            var icon = lucide_name(self.text(j, nv, scope, index)) if j.kind(nv) != J_OBJECT or j.get(nv, "svgPath") < 0 else String("circle")
            return '{"component":"Icon","name":' + json_string(icon) + ',"size":20' + t
        if name == "Image" and self.fetch:  # (the app allows fetching: the picture once it has landed, the caption till then)
            var url = self.text(j, j.get(0, "url"), scope, index)
            if url.startswith("http://") or url.startswith("https://"):
                var pic = self.pics.get(url, "?")
                if pic == "?":
                    self.wants.append(url)
                elif pic != "" and pic != "-":
                    var v = j.text(j.get(0, "variant"))
                    var tall = 80 if v == "icon" or v == "avatar" else (120 if v == "smallFeature" else (260 if v == "largeFeature" else (200 if v == "header" else 180)))
                    var about = self.text(j, j.get(0, "description"), scope, index)
                    return ('{"component":"Picture","name":' + json_string(pic) + ',"height":' + String(tall)
                            + ((',"caption":' + json_string(_cut(about, 200))) if about.byte_length() > 0 else String("")) + t)
        if name == "Image" or name == "Video" or name == "AudioPlayer":  # (not fetched: a labelled icon)
            var variant = j.text(j.get(0, "variant"))
            var icon = String("video") if name == "Video" else (String("play") if name == "AudioPlayer" else (String("users") if variant == "avatar" else String("image")))
            var about = self.text(j, j.get(0, "description"), scope, index)
            if about.byte_length() == 0:
                about = name if name != "AudioPlayer" else String("Audio")
            return ('{"component":"HStack","gap":"s","children":[{"component":"Icon","name":"' + icon + '","size":' + ("16" if variant == "icon" else "24")
                    + '},{"component":"Text","text":' + json_string(_cut(about, 200)) + ',"style":"caption"}]' + t)
        if name == "Tabs":
            var titles = List[String]()
            var bodies = List[String]()
            var tl = j.get(0, "tabs")
            for i in range(min(j.size(tl), 8)):
                var tab = j.at(tl, i)
                titles.append(_cut(self.text(j, j.get(tab, "title"), scope, index), 100))
                var c = j.get(tab, "child")
                bodies.append(self.node(j.text(c), scope, index, stack, view) if j.kind(c) == J_STRING else String('{"component":"Spacer"}'))
            if len(titles) == 1:
                return '{"component":"VStack","children":[{"component":"Text","text":' + json_string(titles[0]) + ',"style":"headline"},' + bodies[0] + "]" + t
            var ts = String("")
            var bs = String("")
            for i in range(len(titles)):
                ts += ("," if i > 0 else "") + json_string(titles[i])
                bs += ("," if i > 0 else "") + bodies[i]
            return '{"component":"Tabs","tabs":[' + ts + '],"children":[' + bs + "]" + t
        if name == "Modal":  # (a section the trigger's words open: Disclosure)
            var trig = j.text(j.get(0, "trigger"))
            var title = self.first_text(trig, scope, index)
            var inner = self.child(j, "content", scope, index, stack, view)
            return '{"component":"Disclosure","title":' + json_string(_cut(title if title.byte_length() > 0 else String("More"), 200)) + ',"children":[' + inner + "]" + t
        if name == "Button":
            var c = j.text(j.get(0, "child"))
            var label = self.first_text(c, scope, index)
            var act = j.get(0, "action")
            var ev = j.get(act, "event")
            if label.byte_length() == 0:
                label = humanized(j.text(j.get(ev, "name"))) if ev >= 0 else String("OK")
            var icon = self.first_icon(c)
            var variant = j.text(j.get(0, "variant"))
            var k = len(self.acts)
            var off = self.failing(j, scope, index)[0]  # (a failing check disables it: the spec's button validation)
            self.acts.append(Act(id, scope, index, off))
            return ('{"component":"Button","label":' + json_string(_cut(label, 100)) + ',"action":"a2ui_' + String(k) + '"'
                    + (',"style":"prominent"' if variant == "primary" else String("")) + ((',"icon":' + json_string(icon)) if icon.byte_length() > 0 else String(""))
                    + (',"disabled":true' if off else String("")) + t)
        if name == "TextField":
            var vn = j.get(0, "value")
            var variant = j.text(j.get(0, "variant"))
            var bind = self.input(Input(self.bound(j, vn, scope), IN_NUMBER if variant == "number" else IN_TEXT, List[String](), List[String](), ""),
                                  json_string(self.text(j, vn, scope, index)), view)
            var label = _cut(self.text(j, j.get(0, "label"), scope, index), 200)
            var hint = _cut(self.text(j, j.get(0, "placeholder"), scope, index), 200)
            return ('{"component":"' + ("TextArea" if variant == "longText" else "TextField") + '","label":' + json_string(label)
                    + ((',"placeholder":' + json_string(hint)) if hint.byte_length() > 0 else String("")) + ',"bind":"' + bind + '"' + t)
        if name == "CheckBox":
            var vn = j.get(0, "value")
            var bind = self.input(Input(self.bound(j, vn, scope), IN_BOOL, List[String](), List[String](), ""),
                                  json_bool(json_truthy(self.value(j, vn, scope, index))), view)
            var label = _cut(self.text(j, j.get(0, "label"), scope, index), 200)
            return '{"component":"Checkbox","label":' + json_string(label if label.byte_length() > 0 else String(" ")) + ',"bind":"' + bind + '"' + t
        if name == "ChoicePicker":
            var vn = j.get(0, "value")
            var chosen = List[String]()
            try:
                var cj = Json.parse(self.value(j, vn, scope, index))
                if cj.kind(0) == J_ARRAY:
                    for i in range(cj.size(0)):
                        chosen.append(json_text(cj.dump(cj.at(0, i))))
                elif cj.kind(0) == J_STRING:
                    chosen.append(cj.text(0))
            except:
                pass
            var labels = List[String]()
            var values = List[String]()
            var on = j.get(0, "options")
            for i in range(min(j.size(on), 30)):
                var o = j.at(on, i)
                labels.append(_cut(self.text(j, j.get(o, "label"), scope, index), 100))
                values.append(json_text(j.dump(j.get(o, "value"))))
            var path = self.bound(j, vn, scope)
            var label = _cut(self.text(j, j.get(0, "label"), scope, index), 200)
            var many = j.text(j.get(0, "variant")) == "multipleSelection" or len(values) < 2
            if many:
                var boxes = String("")
                if label.byte_length() > 0:
                    boxes = '{"component":"Text","text":' + json_string(label) + ',"style":"caption"}'
                for i in range(len(values)):
                    var on_ = False
                    for ref c in chosen:
                        if c == values[i]:
                            on_ = True
                    var bind = self.input(Input(path, IN_MANY, [values[i]], List[String](), ""), json_bool(on_), view)
                    boxes += ("," if boxes.byte_length() > 0 else "") + '{"component":"Checkbox","label":' + json_string(labels[i] if labels[i].byte_length() > 0 else String(" ")) + ',"bind":"' + bind + '"}'
                return '{"component":"VStack","gap":"xs","children":[' + boxes + "]" + t
            var shown = String("")
            for i in range(len(values)):
                if len(chosen) > 0 and chosen[0] == values[i]:
                    shown = labels[i]
            var opts = String("")
            for i in range(len(labels)):
                opts += ("," if i > 0 else "") + json_string(labels[i])
            var kind = String("Segmented") if j.text(j.get(0, "displayStyle")) == "chips" and len(labels) <= 8 else (String("Radio") if len(labels) <= 8 else String("Dropdown"))
            var bind = self.input(Input(path, IN_ONE, values^, labels^, ""), json_string(shown), view)
            return ('{"component":"' + kind + '","options":[' + opts + "]" + ((',"label":' + json_string(label)) if label.byte_length() > 0 else String(""))
                    + ',"bind":"' + bind + '"' + t)
        if name == "Slider":
            var vn = j.get(0, "value")
            var lo = j.real(j.get(0, "min"), 0)
            var hi = j.real(j.get(0, "max"), 100)
            lo = max(-1_000_000.0, min(1_000_000.0, lo))
            hi = max(-1_000_000.0, min(1_000_000.0, hi))
            var steps = j.get(0, "steps")
            var step = String("")
            if steps >= 0 and j.real(steps) >= 1 and (hi - lo) / j.real(steps) >= 1:
                step = ',"step":' + number_text((hi - lo) / j.real(steps))
            var bind = self.input(Input(self.bound(j, vn, scope), IN_SLIDER, List[String](), List[String](), ""),
                                  number_text(json_number(self.value(j, vn, scope, index))), view)
            var label = _cut(self.text(j, j.get(0, "label"), scope, index), 200)
            return ('{"component":"Slider","label":' + json_string(label) + ',"min":' + number_text(lo) + ',"max":' + number_text(hi) + step
                    + ',"bind":"' + bind + '"' + t)
        if name == "DateTimeInput":
            var vn = j.get(0, "value")
            var now = self.text(j, vn, scope, index)
            var label = _cut(self.text(j, j.get(0, "label"), scope, index), 200)
            var dated = j.flag(j.get(0, "enableDate")) or not j.flag(j.get(0, "enableTime"))
            if dated:
                var day = head(now, 10)
                var rest = String(now[byte = 10 :]) if _is_day(now) else String("")  # (the time after a date; what isn't a date has none to keep) (ascii: _is_day)
                var bind = self.input(Input(self.bound(j, vn, scope), IN_DATE, List[String](), List[String](), rest), json_string(day), view)
                return '{"component":"DatePicker","label":' + json_string(label) + ',"bind":"' + bind + '"' + t
            var bind = self.input(Input(self.bound(j, vn, scope), IN_TEXT, List[String](), List[String](), ""), json_string(now), view)
            return '{"component":"TextField","label":' + json_string(label) + ',"placeholder":"HH:MM","bind":"' + bind + '"' + t
        return '{"component":"Skeleton","lines":1' + t  # (never: names are checked when components arrive)

    # ---- the user's edits and actions ----

    def edit(mut self, k: Int, value_json: String) -> Bool:
        """Input k changed on screen to `value_json` (genui's value): the data model updated at its path. False: nothing to do."""
        if k < 0 or k >= len(self.inputs):
            return False
        var one = self.inputs[k].copy()
        if one.who.byte_length() > 0:
            self.touched[one.who] = True
        if one.path.byte_length() == 0:
            return False
        var out = value_json.copy()
        if one.kind == IN_NUMBER:
            try:
                out = number_text(atof(json_text(value_json)))
            except:
                pass
        elif one.kind == IN_ONE:
            var shown = json_text(value_json)
            for i in range(len(one.labels)):
                if one.labels[i] == shown:
                    out = "[" + json_string(one.values[i]) + "]"
        elif one.kind == IN_MANY:
            var on = value_json == "true"
            var list = List[String]()
            try:
                var cj = Json.parse(self.at(one.path))
                for i in range(cj.size(0)):
                    var v = json_text(cj.dump(cj.at(0, i)))
                    if v != one.values[0]:
                        list.append(v)
            except:
                pass
            if on:
                list.append(one.values[0])
            out = "["
            for i in range(len(list)):
                out += ("," if i > 0 else "") + json_string(list[i])
            out += "]"
        elif one.kind == IN_DATE:
            out = json_string(json_text(value_json) + one.rest)
        try:
            self.data.set(one.path, out)
            return True
        except:
            return False

    def context(self, a: Act) -> String:
        """A button's action.event.context with its bindings resolved, as JSON."""
        try:
            var j = Json.parse(self.comps.get(a.comp, "{}"))
            var ev = j.get(j.get(0, "action"), "event")
            var ctx = j.get(ev, "context")
            var out = String("{")
            for i in range(j.size(ctx)):
                out += ("," if i > 0 else "") + json_string(j.key(ctx, i)) + ":" + self.value(j, j.at(ctx, i), a.scope, a.index)
            return out + "}"
        except:
            return "{}"

    def event(self, k: Int) -> String:
        """Button k's action as the client event: {"version":"1.0","action":{name, surfaceId, sourceComponentId, timestamp,
        context[, userMessage]}} ("" when its action is a local function call, which isn't sent)."""
        if k < 0 or k >= len(self.acts) or self.acts[k].disabled:  # (its checks fail: nothing is sent, goal 106 C7)
            return ""
        ref a = self.acts[k]
        try:
            var j = Json.parse(self.comps.get(a.comp, "{}"))
            var ev = j.get(j.get(0, "action"), "event")
            if ev < 0:
                return ""
            var out = ('{"version":"1.0","action":{"name":' + json_string(j.text(j.get(ev, "name"))) + ',"surfaceId":' + json_string(self.id)
                       + ',"sourceComponentId":' + json_string(a.comp) + ',"timestamp":' + json_string(iso_now()))
            var said = j.get(ev, "userMessage")
            if said >= 0:
                out += ',"userMessage":' + json_string(self.text(j, said, a.scope, a.index))
            return out + ',"context":' + self.context(a) + "}}"
        except:
            return ""

    def label_of(self, k: Int) -> String:
        """Button k's words (CopilotKit's visible user message falls back to them)."""
        if k < 0 or k >= len(self.acts):
            return ""
        ref a = self.acts[k]
        try:
            var j = Json.parse(self.comps.get(a.comp, "{}"))
            return self.first_text(j.text(j.get(0, "child")), a.scope, a.index)
        except:
            return ""


def _is_day(text: String) -> Bool:
    """text begins with a date as ISO 8601 writes it: 2026-12-31."""
    if text.byte_length() < 10:
        return False
    var b = text.as_bytes()
    for i in range(10):
        if b[i] != 45 if i == 4 or i == 7 else not (48 <= Int(b[i]) <= 57):
            return False
    return True


def _cut(s: String, most: Int) -> String:
    """At most `most` characters of s (whole characters)."""
    var n = 0
    var end = 0
    for c in s.codepoints():
        if n == most:
            return String(s[byte = 0:end])
        n += 1
        end += c.utf8_byte_length()
    return s


def action_message(event_json: String, label: String) -> String:
    """The visible user message CopilotKit 2.0 writes for an action (buildActionMessageText): userMessage, else the
    context's message or label, else the button's words, else the action's name made readable; then a `key: value` line
    for each other context field."""
    try:
        var j = Json.parse(event_json)
        var a = j.get(0, "action")
        var ctx = j.get(a, "context")
        var head = j.text(j.get(a, "userMessage"))
        if head.strip().byte_length() == 0:
            head = j.text(j.get(ctx, "message"))
        if head.strip().byte_length() == 0:
            head = j.text(j.get(ctx, "label"))
        if head.strip().byte_length() == 0:
            head = label
        if head.strip().byte_length() == 0:
            head = humanized(j.text(j.get(a, "name")))
        var lines = String("")
        for i in range(j.size(ctx)):
            var key = j.key(ctx, i)
            var v = j.at(ctx, i)
            if key == "message" or key == "label" or j.kind(v) == J_NULL:
                continue
            var shown = j.dump(v) if (j.kind(v) == J_OBJECT or j.kind(v) == J_ARRAY) else json_text(j.dump(v))
            lines += ("\n" if lines.byte_length() > 0 else "") + key + ": " + shown
        return String(head.strip()) + (("\n\n" + lines) if lines.byte_length() > 0 else String(""))
    except:
        return label


struct A2ui(Movable):
    """Every A2UI surface an agent made, each shown through mojoui.genui (the same catalog as render_ui)."""

    var surfaces: List[A2Surface]
    var uis: List[GenUi[NoData]]  # surface k's screen
    var base: Int
    var canvas_base: Int
    var catalogs: List[String]  # the catalog ids this renderer speaks (only the basic catalog)
    var errors: List[String]  # error messages for the agent (renderer to agent), oldest first: take_errors()
    var log: List[String]
    var version: Int  # moves on whenever a surface changes
    var font: Font
    var activities: Dict[String, Int]  # AG-UI activity message id → operations applied from it
    # the app's own components as an inline catalog (goal 106 C7)
    var kit: Catalog  # set_catalog()
    var own_id: String  # their catalogId
    var agent_inline: Bool  # the agent said acceptsInlineCatalogs (agent_capabilities)
    # images from URLs (goal 106 C7): off until allow_images()
    var fetch_images: Bool
    var image_cap: Int
    var image_dir: String
    var album: Album  # the pictures that landed (genui's Picture draws them by name)
    var pics: Dict[String, String]  # URL → album name ("" on its way, "-" failed or refused)
    var img_urls: List[String]
    var img_paths: List[String]
    var img_state: List[Int]  # IMG_*
    var img_jobs: List[ArcPointer[CachedFetch]]  # the fetch, on its own thread
    var img_pics: List[Optional[ArcPointer[Picture]]]  # the decode, on its own thread (Picture.opening)
    var img_why: List[String]  # why it failed ("" it didn't)
    var img_files: List[String]  # the picture as decoded: the cache file's bytes under the extension its magic says ("" not yet)
    var images_off: String  # why fetching stayed off though allowed ("" it didn't)

    def __init__(out self, base: Int, canvas_base: Int):
        self.surfaces = List[A2Surface]()
        self.uis = List[GenUi[NoData]]()
        self.base = base
        self.canvas_base = canvas_base
        self.catalogs = [String(BASIC_CATALOG)]
        self.errors = List[String]()
        self.log = List[String]()
        self.version = 0
        self.font = Font()
        self.activities = Dict[String, Int]()
        self.kit = Catalog()
        self.own_id = OWN_CATALOG
        self.agent_inline = False
        self.fetch_images = False
        self.image_cap = IMAGE_CAP
        self.image_dir = ""
        self.album = Album()
        self.pics = Dict[String, String]()
        self.img_urls = List[String]()
        self.img_paths = List[String]()
        self.img_state = List[Int]()
        self.img_jobs = List[ArcPointer[CachedFetch]]()
        self.img_pics = List[Optional[ArcPointer[Picture]]]()
        self.img_why = List[String]()
        self.img_files = List[String]()
        self.images_off = ""

    # ---- catalogs: the basic one, and the app's own as an inline catalog (goal 106 C7) ----

    def set_catalog(mut self, kit: Catalog, catalog_id: String = ""):
        """The app's own components (mojoui.genui.Catalog), offered to the agent as an A2UI inline catalog named
        `catalog_id` (OWN_CATALOG by default) once the agent accepts inline catalogs; surfaces and components on that
        catalogId are drawn through the same Catalog as render_ui's."""
        self.kit = kit.copy()
        if catalog_id.byte_length() > 0:
            self.own_id = catalog_id

    def agent_capabilities(mut self, caps: String) -> String:
        """The agent's A2UI capabilities (agent_capabilities.json: {"1.0": {"supportedCatalogIds": [...],
        "acceptsInlineCatalogs": true}}), from its agent card or however the app learned them. "" read; else why not
        (inline catalogs then stay off)."""
        try:
            var j = Json.parse(caps)
            var v = j.get(0, "1.0")
            if v < 0 or j.kind(v) != J_OBJECT:
                self.agent_inline = False
                return "agent capabilities need a \"1.0\" object"
            self.agent_inline = j.flag(j.get(v, "acceptsInlineCatalogs"))
            return ""
        except e:
            self.agent_inline = False
            return "agent capabilities that aren't JSON (" + String(e) + ")"

    def offers_own(self) -> Bool:
        """The inline catalog is spoken: the app has components of its own and the agent accepts inline catalogs."""
        return self.agent_inline and self.kit.own_count() > 0 and self.own_id.byte_length() > 0

    def catalog_definition(self) -> String:
        """The app's own components as an A2UI catalog definition (catalog_definition.json): each a JSON Schema whose
        `component` is its name, its props as render_ui's schema declares them (a children prop: the spec's ChildList)."""
        var comps = String("{")
        for i in range(self.kit.own_count()):
            ref sp = self.kit.data[].own[i].spec
            var props = String('{"component":{"const":') + json_string(sp.name) + "}"
            var req = String('["component"')
            for ref pr in sp.props:
                if pr.kind == P_CHILDREN:
                    props += "," + json_string(pr.name) + ':{"$ref":"https://a2ui.org/specification/v1_0/common_types.json#/$defs/ChildList","description":' + json_string(pr.about) + "}"
                else:
                    props += "," + json_string(pr.name) + ":" + prop_schema(pr)
                if pr.required:
                    req += "," + json_string(pr.name)
            comps += ("," if i > 0 else "") + json_string(sp.name) + ':{"type":"object","description":' + json_string(sp.about) + ',"properties":' + props + '},"required":' + req + "]}"
        return ('{"catalogId":' + json_string(self.own_id) + ',"protocolVersion":"1.0","title":"The app\'s own components",'
                + '"description":"Components this app adds to the basic catalog, drawn natively by the app. Mix them with basic-catalog components by giving those an @catalogId.",'
                + '"components":' + comps + "}}")

    def v1_capabilities(self) -> String:
        """The renderer's A2UI v1.0 capabilities (renderer_capabilities.json's "1.0"): the basic catalog, and the app's
        own components as an inline catalog only when offers_own()."""
        if not self.offers_own():
            return '{"supportedCatalogIds":[' + json_string(BASIC_CATALOG) + "]}"
        return ('{"supportedCatalogIds":[' + json_string(BASIC_CATALOG) + "," + json_string(self.own_id) + '],"inlineCatalogs":['
                + self.catalog_definition() + "]}")

    def capabilities(self) -> String:
        """a2uiRendererCapabilities: {"1.0": v1_capabilities()}."""
        return '{"1.0":' + self.v1_capabilities() + "}"

    # ---- images from URLs (goal 106 C7) ----

    def allow_images(mut self, max_bytes: Int = IMAGE_CAP, cache_dir: String = ""):
        """Images (A2UI's Image, its url) are fetched from here on: http:// and https:// only (https needs the app's
        Flare transport), at most `max_bytes` each (larger: refused, the caption stays), kept in `cache_dir` (default
        image_dir()), fetched on a thread of their own and decoded on another (mojoui.picture), then drawn as genui's
        Picture. Call poll() often while fetching() (AgentChat does, on its every() timer). Off by default: an agent's
        screen fetches nothing."""
        self.image_cap = max(max_bytes, 1)
        self.image_dir = cache_dir if cache_dir.byte_length() > 0 else image_dir()
        self.fetch_images = self.image_dir.byte_length() > 0
        self.images_off = "" if self.fetch_images else "no folder to keep images in (no XDG_CACHE_HOME, HOME or TMPDIR)"
        if not self.fetch_images:
            self.log.append("A2UI images stay off: " + self.images_off)
        for k in range(len(self.surfaces)):
            if self.live(k):
                self.render(k)

    def fetching(self) -> Bool:
        """An image is on its way (fetched or decoding)."""
        for st in self.img_state:
            if st == IMG_FETCHING or st == IMG_DECODING:
                return True
        return False

    def want(mut self, url: String):
        """Starts fetching `url` (each URL once; past MAX_IMAGES it is refused: its caption stays)."""
        if url in self.pics:
            return
        if len(self.img_urls) >= MAX_IMAGES:
            self.pics[url] = "-"
            self.log.append("A2UI image not fetched (more than " + String(MAX_IMAGES) + "): " + url)
            return
        var path = self.image_dir + "/" + url_key(url) + ".img"
        self.pics[url] = ""
        self.img_urls.append(url)
        self.img_paths.append(path)
        self.img_state.append(IMG_FETCHING)
        self.img_jobs.append(ArcPointer(fetch_cached(url, path, IMAGE_AGENT, decode=False)))
        self.img_pics.append(None)
        self.img_why.append("")
        self.img_files.append("")

    def image_failed(mut self, i: Int, why: String):
        """Image i didn't show: its caption stays, and its files go (so a bad download isn't read from the cache
        again: the next run fetches it afresh)."""
        _ = libc.unlink(self.img_paths[i])  # (libc's: std.os.remove reads errno through get_errno, which Android and iOS refuse)
        if self.img_files[i].byte_length() > 0:
            _ = libc.unlink(self.img_files[i])
        self.img_state[i] = IMG_FAILED
        self.img_why[i] = why
        self.pics[self.img_urls[i]] = "-"
        self.log.append("A2UI image " + self.img_urls[i] + ": " + why)

    def poll(mut self) -> Bool:
        """Takes the images that landed (fetched, then decoded) and draws the surfaces again with them; True when
        something changed (a picture landed or one failed)."""
        var changed = False
        for i in range(len(self.img_urls)):
            if self.img_state[i] == IMG_FETCHING and self.img_jobs[i][].ready():
                var status = self.img_jobs[i][].status()
                var problem = self.img_jobs[i][].problem()
                var body = self.img_jobs[i][].take_body()
                var size = len(body)
                changed = True
                if status != 200:
                    self.image_failed(i, problem if problem.byte_length() > 0 else "the server answered " + String(status))
                elif size > self.image_cap:
                    self.image_failed(i, "larger than " + String(self.image_cap) + " bytes (" + String(size) + ")")
                elif size == 0:
                    self.image_failed(i, "an empty reply")
                else:
                    # the decoders choose by extension (the Mac's AVFoundation reads anything not named as a still
                    # as a video): the bytes say what it is, and a copy is named for it beside the cache file
                    var kind = image_kind(Span(body))
                    var named = self.img_paths[i] + "." + kind
                    if kind == "":
                        self.image_failed(i, "not a picture (not PNG, JPEG, GIF, WebP, BMP, TIFF or HEIC)")
                    elif not write_file(named, Span(body)):
                        self.image_failed(i, "couldn't keep it in " + self.image_dir)
                    else:
                        self.img_files[i] = named
                        try:
                            self.img_pics[i] = ArcPointer(Picture.opening(named))
                            self.img_state[i] = IMG_DECODING
                        except e:
                            self.image_failed(i, String(e))
            elif self.img_state[i] == IMG_DECODING and self.img_pics[i]:
                var pic = self.img_pics[i].value().copy()
                _ = pic[].poll()
                if pic[].ready():
                    var name = "a2ui_img_" + String(i)
                    self.album.names.append(name)
                    self.album.abouts.append(self.img_urls[i])
                    self.album.pictures.append(pic.copy())
                    self.pics[self.img_urls[i]] = name
                    self.img_state[i] = IMG_READY
                    self.img_pics[i] = None
                    changed = True
                elif pic[].problem.byte_length() > 0:
                    self.image_failed(i, "not a picture: " + pic[].problem)
                    self.img_pics[i] = None
                    changed = True
        if changed:
            for k in range(len(self.surfaces)):
                if self.live(k):
                    self.render(k)
        return changed

    def image_problem(self, url: String) -> String:
        """Why the image at `url` didn't show ("" it did, or is on its way, or was never asked for)."""
        for i in range(len(self.img_urls)):
            if self.img_urls[i] == url:
                return self.img_why[i]
        return ""

    def owns(self, message: Int) -> Bool:
        return message >= self.base and message < self.base + MAX_SURFACES * MAX_CONTROLS

    def find(self, id: String) -> Int:
        """The live (not deleted) surface of that id, or -1."""
        for k in range(len(self.surfaces)):
            if self.surfaces[k].id == id and not self.surfaces[k].deleted:
                return k
        return -1

    def live(self, k: Int) -> Bool:
        return k >= 0 and k < len(self.surfaces) and not self.surfaces[k].deleted

    def count(self) -> Int:
        var n = 0
        for ref s in self.surfaces:
            if not s.deleted:
                n += 1
        return n

    def fail(mut self, code: String, surface: String, path: String, why: String) -> String:
        """Notes the spec's error message for the agent and returns `why`. VALIDATION_FAILED carries a path; a surface
        id or nothing else identifies the others."""
        var body = '{"code":' + json_string(code)
        if code == "VALIDATION_FAILED":
            body += ',"surfaceId":' + json_string(surface) + ',"path":' + json_string(path)
        elif surface.byte_length() > 0:
            body += ',"surfaceId":' + json_string(surface)
        body += ',"message":' + json_string(why) + "}"
        if len(self.errors) < MAX_ERRORS:
            self.errors.append('{"version":"1.0","error":' + body + "}")
        self.log.append("A2UI refused: " + why)
        return why

    def take_errors(mut self) -> List[String]:
        var out = self.errors^
        self.errors = List[String]()
        return out^

    # ---- the agent's messages ----

    def apply(mut self, message: String, via: String = "", after: Int = 0) -> String:
        """One agent-to-renderer message (JSON text). "" when applied; else why not (the spec's error is in `errors`)."""
        try:
            var j = Json.parse(message)
            return self.apply_json(j, 0, via, after)
        except e:
            return self.fail("VALIDATION_FAILED", "", "/", "an A2UI message that isn't JSON (" + String(e) + ")")

    def apply_json(mut self, j: Json, m: Int, via: String = "", after: Int = 0) -> String:
        if j.kind(m) != J_OBJECT:
            return self.fail("VALIDATION_FAILED", "", "/", "an A2UI message must be an object")
        var ver = j.get(m, "version")  # (required by agent_to_renderer.json for all six messages: const "1.0")
        if ver < 0:
            return self.fail("VALIDATION_FAILED", "", "/version", "an A2UI message needs \"version\": \"1.0\"")
        if j.kind(ver) != J_STRING or j.text(ver) != A2UI_VERSION:
            return self.fail("VALIDATION_FAILED", "", "/version", "A2UI " + j.dump(ver) + " isn't spoken here (1.0 only)")
        var c = j.get(m, "createSurface")
        if c >= 0:
            return self.create(j, c, via, after)
        var u = j.get(m, "updateComponents")
        if u >= 0:
            return self.update_components(j, u)
        var d = j.get(m, "updateDataModel")
        if d >= 0:
            return self.update_data(j, d)
        var x = j.get(m, "deleteSurface")
        if x >= 0:
            var k = self.find(j.text(j.get(x, "surfaceId")))
            if k < 0:
                return self.fail("SURFACE_NOT_FOUND", j.text(j.get(x, "surfaceId")), "", "deleteSurface: no surface " + json_string(j.text(j.get(x, "surfaceId"))))
            self.surfaces[k].deleted = True
            self.uis[k] = GenUi[NoData]("", self.base + self.surfaces[k].slot * MAX_CONTROLS, self.canvas_base + self.surfaces[k].slot * MAX_NODES)
            self.version += 1
            return ""
        var f = j.get(m, "callRendererFunction")
        if f >= 0:  # (none of the basic catalog's functions may be called by the agent: all are rendererOnly)
            var body = ('{"code":"INVALID_FUNCTION_CALL","message":' + json_string("no function here may be called by the agent")
                        + ',"functionCallId":' + json_string(j.text(j.get(f, "functionCallId"))) + "}")
            if len(self.errors) < MAX_ERRORS:
                self.errors.append('{"version":"1.0","error":' + body + "}")
            return "callRendererFunction refused (INVALID_FUNCTION_CALL)"
        if j.get(m, "agentFunctionResponse") >= 0:
            return ""  # (this renderer never calls the agent's functions: an answer nobody asked for)
        return self.fail("VALIDATION_FAILED", "", "/", "not an A2UI v1.0 message (no createSurface, updateComponents, updateDataModel or deleteSurface)")

    def create(mut self, j: Json, c: Int, via: String, after: Int) -> String:
        var id = j.text(j.get(c, "surfaceId"))
        if id.byte_length() == 0:
            return self.fail("VALIDATION_FAILED", "", "/createSurface/surfaceId", "createSurface needs a surfaceId")
        for i in range(j.size(c)):  # (agent_to_renderer.json: additionalProperties false; theme was removed in v1.0)
            var key = j.key(c, i)
            if not (key == "surfaceId" or key == "catalogId" or key == "sendDataModel" or key == "components" or key == "dataModel"
                    or key == "metadata"):
                return self.fail("VALIDATION_FAILED", id, "/createSurface/" + key,
                                 "createSurface has no " + json_string(key) + (" (removed in A2UI v1.0)" if key == "theme" else String("")))
        if self.find(id) >= 0:
            return self.fail("INTEGRITY_ERROR", id, "", "createSurface: the surface " + json_string(id) + " exists (delete it first)")
        var cat = j.text(j.get(c, "catalogId"))
        if not self.speaks(cat):
            return self.fail("VALIDATION_FAILED", id, "/createSurface/catalogId",
                             "the catalog " + json_string(cat) + " isn't supported (this renderer speaks " + BASIC_CATALOG
                             + ((" and " + self.own_id) if self.offers_own() else String("")) + ")")
        var slot = len(self.surfaces)
        for k in range(len(self.surfaces)):  # (a deleted surface's messages are free again)
            if self.surfaces[k].deleted:
                slot = k
                break
        if slot >= MAX_SURFACES:
            return self.fail("SURFACE_LIMIT", id, "", "more than " + String(MAX_SURFACES) + " surfaces at once")
        var s = A2Surface(id, cat, slot)
        s.send_data = j.flag(j.get(c, "sendDataModel"))
        s.via = via
        s.after = after
        var dm = j.get(c, "dataModel")
        if dm >= 0:
            if j.kind(dm) != J_OBJECT:
                return self.fail("VALIDATION_FAILED", id, "/createSurface/dataModel", "the data model must be an object")
            try:
                s.data = JDoc.of(j, dm)
            except e:
                return self.fail("VALIDATION_FAILED", id, "/createSurface/dataModel", String(e))
        var empty = GenUi[NoData]("", self.base + slot * MAX_CONTROLS, self.canvas_base + slot * MAX_NODES)
        if slot == len(self.surfaces):
            self.surfaces.append(s^)
            self.uis.append(empty^)
        else:
            self.surfaces[slot] = s^
            self.uis[slot] = empty^
        var comps = j.get(c, "components")
        if comps >= 0:
            var why = self.upsert(slot, j, comps, "/createSurface/components")
            if why != "":  # (refused whole: no half-made surface stays, so the agent can send it again with the same id)
                self.surfaces[slot].deleted = True
                self.uis[slot] = GenUi[NoData]("", self.base + slot * MAX_CONTROLS, self.canvas_base + slot * MAX_NODES)
                return why
        self.render(slot)
        return self.surfaces[slot].problem

    def speaks(self, catalog: String) -> Bool:
        for ref c in self.catalogs:
            if c == catalog:
                return True
        return self.offers_own() and catalog == self.own_id

    def upsert(mut self, k: Int, j: Json, list: Int, where: String) -> String:
        """Components added or replaced on surface k (each checked: an id, a basic-catalog component, its catalog)."""
        var id = self.surfaces[k].id
        if j.kind(list) != J_ARRAY:
            return self.fail("VALIDATION_FAILED", id, where, "components must be a list")
        for i in range(j.size(list)):
            var c = j.at(list, i)
            var at = where + "/" + String(i)
            var cid = j.text(j.get(c, "id"))
            if j.kind(c) != J_OBJECT or cid.byte_length() == 0:
                return self.fail("VALIDATION_FAILED", id, at + "/id", "a component without its id")
            var cat = _key(j, c, "catalogId")
            if cat >= 0 and not self.speaks(j.text(cat)):
                return self.fail("VALIDATION_FAILED", id, at + "/@catalogId", "the catalog " + json_string(j.text(cat)) + " isn't supported")
            var name = j.text(j.get(c, "component"))
            var resolved = j.text(cat) if cat >= 0 else self.surfaces[k].catalog  # (its own @catalogId, else its surface's: no fallback)
            if self.offers_own() and resolved == self.own_id:
                if self.kit.find(name) < 0:
                    return self.fail("VALIDATION_FAILED", id, at + "/component", "unknown component " + json_string(name) + " (not in the catalog " + self.own_id + ")")
            elif not basic_component(name):
                return self.fail("VALIDATION_FAILED", id, at + "/component", "unknown component " + json_string(name) + " (not in the basic catalog)")
            if cid not in self.surfaces[k].comps:
                if len(self.surfaces[k].order) >= MAX_COMPONENTS:
                    return self.fail("VALIDATION_FAILED", id, at, "more than " + String(MAX_COMPONENTS) + " components")
                self.surfaces[k].order.append(cid)
            self.surfaces[k].comps[cid] = j.dump(c)
        return ""

    def update_components(mut self, j: Json, u: Int) -> String:
        var sid = j.text(j.get(u, "surfaceId"))
        var k = self.find(sid)
        if k < 0:
            return self.fail("SURFACE_NOT_FOUND", sid, "", "updateComponents: no surface " + json_string(sid))
        var why = self.upsert(k, j, j.get(u, "components"), "/updateComponents/components")
        if why != "":
            return why
        self.render(k)
        return self.surfaces[k].problem

    def update_data(mut self, j: Json, d: Int) -> String:
        var sid = j.text(j.get(d, "surfaceId"))
        var k = self.find(sid)
        if k < 0:
            return self.fail("SURFACE_NOT_FOUND", sid, "", "updateDataModel: no surface " + json_string(sid))
        var pn = j.get(d, "path")
        var path = j.text(pn) if pn >= 0 else String("/")
        if path == "/":
            path = ""
        var v = j.get(d, "value")
        try:
            if v < 0 or j.kind(v) == J_NULL:  # (no value, or null: the key goes)
                if path == "":
                    self.surfaces[k].data = JDoc.parse("{}")
                elif self.surfaces[k].data.find(path) >= 0:
                    self.surfaces[k].data.patch('[{"op":"remove","path":' + json_string(path) + "}]")
            elif path == "":
                if j.kind(v) != J_OBJECT:
                    return self.fail("VALIDATION_FAILED", sid, "/updateDataModel/value", "the data model's root must be an object")
                self.surfaces[k].data = JDoc.of(j, v)
            else:
                try:
                    self.surfaces[k].data.set(path, j.dump(v))
                except:  # (an index one past a list's end, or "-": the item is added, as JSON Patch's add does)
                    self.surfaces[k].data.patch('[{"op":"add","path":' + json_string(path) + ',"value":' + j.dump(v) + "}]")
        except e:
            return self.fail("VALIDATION_FAILED", sid, "/updateDataModel/path", "updateDataModel " + json_string(path) + ": " + String(e))
        self.render(k)
        return self.surfaces[k].problem

    def render(mut self, k: Int):
        """Surface k translated and handed to genui again (what the person had open, a tab or a section, stays)."""
        self.version += 1
        var slot = self.surfaces[k].slot
        var base = self.base + slot * MAX_CONTROLS
        var canvases = self.canvas_base + slot * MAX_NODES
        if "root" not in self.surfaces[k].comps:  # (nothing shows until there's a root: a card loading)
            self.surfaces[k].problem = ""
            self.surfaces[k].shown = 0
            self.uis[k] = GenUi[NoData]('{"ui":{"component":"Card","children":[{"component":"Skeleton","lines":2}]}}', base, canvases)
            return
        self.surfaces[k].fetch = self.fetch_images
        self.surfaces[k].pics = self.pics.copy()
        self.surfaces[k].kit = self.kit.copy()
        self.surfaces[k].own_id = self.own_id if self.offers_own() else String("")
        var args = self.surfaces[k].translate()
        self.surfaces[k].ui_json = args
        var wants = self.surfaces[k].wants.copy()
        for ref u in wants:
            self.want(u)
        var fresh = GenUi[NoData](args, base, canvases, NoData(), self.album, self.kit, tagged=True)
        var why = fresh.problem.copy()
        if self.surfaces[k].cycle != "":
            why = "the component " + json_string(self.surfaces[k].cycle) + " is inside itself"
        if why != "" and why != self.surfaces[k].problem:
            var sid = self.surfaces[k].id.copy()
            _ = self.fail("VALIDATION_FAILED", sid, "/updateComponents", why)
        self.surfaces[k].problem = why
        if why == "":
            self.surfaces[k].most = max(self.surfaces[k].most, self.surfaces[k].shown)
            if len(fresh.controls) == len(self.uis[k].controls):
                fresh.picks = self.uis[k].picks.copy()
        self.uis[k] = fresh^

    # ---- AG-UI activities (CopilotKit 2.0's way, D-10605) ----

    def activity(mut self, kind: String, id: String, content: String, after: Int) -> Int:
        """An ACTIVITY_SNAPSHOT's content (or an ACTIVITY_DELTA's appended operations, as {"operations": [...]}) of an A2UI
        activity: the operations not applied yet from that activity message, applied in order. How many were refused."""
        var refused = 0
        try:
            var j = Json.parse(content)
            var ops = j.get(0, "operations")
            if ops < 0:
                ops = j.get(0, "a2ui_operations")
            var done = self.activities.get(id, 0)
            for i in range(done, j.size(ops)):
                if self.apply_json(j, j.at(ops, i), kind, after) != "":
                    refused += 1
            self.activities[id] = max(done, j.size(ops))
        except:
            refused += 1
        return refused

    def delta(mut self, kind: String, id: String, patch: String, after: Int) -> Int:
        """An ACTIVITY_DELTA's JSON Patch: each `add` to /operations/- (or /a2ui_operations/-) applied, and an add at an
        explicit index when that index is the list's end (the same append); an add inside the list is refused (what was
        applied can't be taken back); the rest (status, rejected) only noted. How many were refused."""
        var refused = 0
        try:
            var j = Json.parse(patch)
            for i in range(j.size(0)):
                var op = j.at(0, i)
                if j.text(j.get(op, "op")) != "add":
                    continue
                var path = j.text(j.get(op, "path"))
                var rest = String("")
                if path.startswith("/operations/"):
                    rest = String(path[byte = 12 :])
                elif path.startswith("/a2ui_operations/"):
                    rest = String(path[byte = 17 :])
                else:
                    continue
                var done = self.activities.get(id, 0)
                if rest != "-" and rest != String(done):  # (an index that isn't the end: an insertion)
                    refused += 1
                    self.log.append("A2UI activity " + id + ": an operation added at " + path + " (applied so far: " + String(done) + ") ignored")
                    continue
                if self.apply_json(j, j.get(op, "value"), kind, after) != "":
                    refused += 1
                self.activities[id] = done + 1
        except:
            refused += 1
        return refused

    # ---- threads (goal 106 M4: mojoui.agentthreads keeps a thread's surfaces) ----

    def clear(mut self):
        """No surfaces (another thread opens)."""
        self.surfaces = List[A2Surface]()
        self.uis = List[GenUi[NoData]]()
        self.errors = List[String]()
        self.log = List[String]()
        self.activities = Dict[String, Int]()
        self.version += 1

    def snapshot(self, dropped: Int = 0) -> String:
        """The live surfaces as they stand, to make them again with restore(): each as one createSurface carrying its
        components (in the order sent) and its data model, with the AG-UI activity it came by and where the chat shows it
        (`dropped`: messages left out of the saved thread before it, so its place moves up), and how many operations each
        activity message has applied (a later delta of the same activity goes on from there)."""
        var out = String('{"surfaces":[')
        var n = 0
        for ref s in self.surfaces:
            if s.deleted:
                continue
            var comps = String("[")
            for i in range(len(s.order)):
                comps += ("," if i > 0 else "") + s.comps.get(s.order[i], String("{}"))
            var create = ('{"version":"1.0","createSurface":{"surfaceId":' + json_string(s.id) + ',"catalogId":' + json_string(s.catalog)
                          + ',"sendDataModel":' + ("true" if s.send_data else "false") + ',"dataModel":' + s.data.dump() + ',"components":' + comps + "]}}")
            out += ("," if n > 0 else "") + '{"via":' + json_string(s.via) + ',"after":' + String(max(s.after - dropped, 0)) + ',"message":' + create + "}"
            n += 1
        out += '],"activities":{'
        var k = 0
        for e in self.activities.items():
            out += ("," if k > 0 else "") + json_string(e.key) + ":" + String(e.value)
            k += 1
        return out + "}}"

    def restore(mut self, snapshot: String) -> Int:
        """The surfaces snapshot() wrote, made again (any before go); how many couldn't be (a damaged snapshot: none). Errors
        met on the way aren't sent to the agent: it never saw these surfaces fail."""
        self.clear()
        var refused = 0
        if snapshot.byte_length() == 0:
            return 0
        try:
            var j = Json.parse(snapshot)
            var list = j.get(0, "surfaces")
            for i in range(min(j.size(list), MAX_SURFACES)):
                var one = j.at(list, i)
                var after = j.get(one, "after")
                if self.apply_json(j, j.get(one, "message"), j.text(j.get(one, "via")), Int(j.number(after)) if after >= 0 else 0) != "":
                    refused += 1
            var acts = j.get(0, "activities")
            for i in range(j.size(acts)):
                self.activities[j.key(acts, i)] = Int(j.number(j.at(acts, i)))
        except:
            refused += 1
        self.errors = List[String]()
        return refused

    # ---- what the person does ----

    def surface_of(self, message: Int) -> Int:
        var slot = (message - self.base) // MAX_CONTROLS
        for k in range(len(self.surfaces)):
            if self.surfaces[k].slot == slot and not self.surfaces[k].deleted:
                return k
        return -1

    def handle(mut self, e: Event) -> String:
        """A control on a surface was used: an input's edit goes into the data model (and the surface re-renders); a button's
        action comes back as the client event JSON ("" for anything else)."""
        var k = self.surface_of(e.message)
        if k < 0:
            return ""
        var act = self.uis[k].handle(e, self.surfaces[k].shown_state, self.font)
        if act.kind == ACT_STATE and act.bind.startswith("/v/i"):
            try:
                var i = atol(String(act.bind[byte = 4 :]))
                if self.surfaces[k].edit(Int(i), act.value):
                    self.render(k)
            except:
                pass
            self.version += 1
            return ""
        if act.kind == ACT_ACTION and act.action.startswith("a2ui_"):
            try:
                var i = Int(atol(String(act.action[byte = 5 :])))
                var ev = self.surfaces[k].event(i)
                if ev == "":
                    self.log.append("A2UI: a local function call (not run here)")
                return ev
            except:
                return ""
        self.version += 1
        return ""

    def press(mut self, surface: String, component: String) -> String:
        """The client event of the button `component` on `surface` as a click would send it (tests; "" when not shown)."""
        var k = self.find(surface)
        if k < 0:
            return ""
        for i in range(len(self.surfaces[k].acts)):
            if self.surfaces[k].acts[i].comp == component:
                return self.surfaces[k].event(i)
        return ""

    def label_for(self, event_json: String) -> String:
        """The words of the button an event came from."""
        try:
            var j = Json.parse(event_json)
            var a = j.get(0, "action")
            var k = self.find(j.text(j.get(a, "surfaceId")))
            if k < 0:
                return ""
            for i in range(len(self.surfaces[k].acts)):
                if self.surfaces[k].acts[i].comp == j.text(j.get(a, "sourceComponentId")):
                    return self.surfaces[k].label_of(i)
        except:
            pass
        return ""

    def data_models(self) -> String:
        """A2UI's a2uiRendererDataModel for the surfaces made with sendDataModel ("" when none)."""
        var parts = String("")
        for ref s in self.surfaces:
            if s.send_data and not s.deleted:
                parts += ("," if parts.byte_length() > 0 else "") + json_string(s.id) + ":" + s.data.dump()
        if parts.byte_length() == 0:
            return ""
        return '{"version":"1.0","surfaces":{' + parts + "}}"

    def legacy(self, event_json: String) -> Bool:
        """The event's surface came by the older `a2ui-surface` activity (its agent reads forwardedProps.a2uiAction)."""
        try:
            var j = Json.parse(event_json)
            var k = self.find(j.text(j.get(j.get(0, "action"), "surfaceId")))
            return k >= 0 and self.surfaces[k].via == ACTIVITY_LEGACY
        except:
            return False

    # ---- the screen ----

    def view(self, k: Int, version: Int = 0) -> View:
        ref s = self.surfaces[k]
        if s.problem != "":
            return Warning([Text("This screen from the agent can't be shown", style=HEADLINE), Text(s.problem, style=CAPTION)]).tag("a2ui:" + s.id)
        return self.uis[k].view(s.shown_state, version + self.version).tag("a2ui:" + s.id)

    def shown_after(self, after: Int) -> List[Int]:
        """The live surfaces a chat shows after its `after`-th message, in the order they came."""
        var out = List[Int]()
        for k in range(len(self.surfaces)):
            if not self.surfaces[k].deleted and self.surfaces[k].after == after:
                out.append(k)
        return out^

    def draw(mut self, canvas: Int, mut surface: Surface, p: Palette):
        for k in range(len(self.uis)):
            if self.uis[k].draws(canvas):
                self.uis[k].draw(canvas, surface, p, self.surfaces[k].shown_state, self.font)
