# mojoui.systemask (goal 82): what an app asks the operating system for in its own words, from update(), with no button to hang it
# on: the system's file picker and save dialog, its print dialog for a PDF, its share sheet, full screen. Each host does it with
# the platform's own API (GTK: GtkFileDialog, GtkPrintUnixDialog + GtkPrintJob, GtkFileLauncher, gtk_window_fullscreen; AppKit:
# NSOpenPanel, NSSavePanel, PDFKit's print operation, NSSharingServicePicker, toggleFullScreen:) and answers with an Event.
#
#   var sys = SystemAsks()                       in the app; App.asks() returns sys.take()
#   sys.pick_file(PICKED, "Add a picture", ".png,.jpg,.jpeg,.webp,.gif")   → Event(PICKED, text=path) once per file chosen (nothing: cancelled)
#   sys.save_file(SAVED, "Save the PDF", "Note.pdf")                        → Event(SAVED, text=path); the app writes it
#   sys.print_pdf(PRINTED, "/tmp/note.pdf", "Garden plan")                  → Event(PRINTED, text="printed" | "cancelled" | why it failed)
#   sys.share(SHARED, "/tmp/note.png")                                       → Event(SHARED, text="shown" | why not)
#                                                                             (iPhone: "shown" once the sheet is up; "couldn't be shown now" if
#                                                                             UIKit hasn't presented it 5 s later or another share displaced it)
#   sys.full_screen(True)                                                    (no answer)
#   sys.haptic("light" | "medium" | "heavy" | "success" | "warning")         (no answer; a tap felt on a phone: UIKit's
#                                                                             UIImpactFeedbackGenerator, Android's
#                                                                             performHapticFeedback / VibrationEffect
#                                                                             (goal 89); other hosts print it)
#   sys.locate(LOCATED)                                                      → Event(LOCATED, text="lat,lon,acc", number=1) or
#                                                                             (why, number=0): mojoui.location (goal 89)
#   sys.open_url("https://gitaway.me/trip/booking?block=b-in", OPENED)        a link out with the platform's own opener (goal 92): a web page,
#                                                                             a call (tel:), directions (geo:, see directions()), a wallet pass:
#                                                                             UIKit's openURL:options:completionHandler:, Android's ACTION_VIEW
#                                                                             intent, GTK's GtkUriLauncher, a new tab on the web
#                                                                             → Event(OPENED, text="opened" | why not) when OPENED isn't 0
#   sys.copy(COPIED, "K7Q2XM")                                               the words on the system clipboard (UIPasteboard, ClipboardManager,
#                                                                             GdkClipboard, navigator.clipboard) → Event(COPIED, "copied" | why not)
#   sys.schedule_notify("airport-1", "Be at LIS by 18:40", "TP 1338 …", 3600, SCHEDULED)
#                                                                             a local notification `delay_s` from now, kept by the system
#                                                                             (UNUserNotificationCenter with a time-interval trigger; Android's
#                                                                             AlarmManager and a notification channel; no push service): the same id
#                                                                             replaces it → Event(SCHEDULED, "scheduled" | why not). Desktop hosts
#                                                                             and the web print it and answer why they don't keep it
#   sys.cancel_notify("airport-1")                                           taken back ("" : every reminder this app scheduled)
#
# Tests can't drive a system dialog; a host prints "ASK: <kind> <title>" when it opens one and the test step `answer:<text>`
# answers the last one asked as the dialog would (MOJOUI_ASK_DRY=1: dialogs aren't opened at all, only printed).

from std.sys import is_defined

comptime ASK_PICK = 1
comptime ASK_SAVE = 2
comptime ASK_PRINT = 3
comptime ASK_SHARE = 4
comptime ASK_FULLSCREEN = 5
comptime ASK_HAPTIC = 6  # (Soak Mission × omxcode: the phone's taptic engine; `title` is the style)
comptime ASK_LOCATE = 7  # (goal 89: where the phone is, once; mojoui.location)
comptime ASK_OPEN_URL = 8  # (goal 92: a link out; `title` is the URL)
comptime ASK_COPY = 9  # (goal 92: words to the clipboard; `title` is the text)
comptime ASK_NOTIFY = 10  # (goal 92: a local notification; title, body in `path`, "id|delay seconds" in `accept`)
comptime ASK_UNNOTIFY = 11  # (goal 92: one taken back; `accept` is its id, "" for all)
comptime NOTIFY_MAX = 60  # iOS keeps at most 64 pending local notifications per app and drops the rest silently: ask for the soonest 60


@fieldwise_init
struct SystemAsk(Copyable, Movable):
    var kind: Int
    var msg: Int  # the answer's message (0: none wanted)
    var title: String  # the dialog's title, a print job's name
    var path: String  # the file to print or share; a save dialog's suggested name
    var accept: String  # a picker's file types (".png,.jpg"); "1"/"0" for full screen

    def kind_name(self) -> String:
        var names: List[String] = ["", "pick", "save", "print", "share", "fullscreen", "haptic", "locate", "open_url", "copy", "notify", "unnotify"]
        return names[self.kind] if self.kind > 0 and self.kind < len(names) else String("?")

    def notify_id(self) -> String:
        """A notify or unnotify ask's id."""
        var bar = self.accept.find("|").or_else(-1)
        return String(self.accept[byte=0:bar]) if bar >= 0 else self.accept

    def notify_delay(self) -> Int:
        """A notify ask's delay in seconds (≥ 0)."""
        var bar = self.accept.find("|").or_else(-1)
        if bar < 0:
            return 0
        try:
            return max(Int(String(self.accept[byte = bar + 1 :])), 0)
        except:
            return 0

    def line(self) -> String:
        """What every host prints for it after `ASK: ` (checks and a phone's console read it): `<kind> <title>[ <path>]`, as goal 82
        wrote it; a notify says its id and delay: `notify <id> in <s>s <title> · <body>`."""
        if self.kind == ASK_NOTIFY:
            return "notify " + self.notify_id() + " in " + String(self.notify_delay()) + "s " + self.title + (" · " + self.path if self.path != "" else "")
        if self.kind == ASK_UNNOTIFY:
            return "unnotify " + (self.notify_id() if self.notify_id() != "" else "all")
        return self.kind_name() + " " + self.title + (" " + self.path if self.path != "" else "")


struct SystemAsks(Movable):
    """The app's outbox of system asks (App.asks returns take())."""
    var asks: List[SystemAsk]

    def __init__(out self):
        self.asks = List[SystemAsk]()

    def pick_file(mut self, msg: Int, title: String, accept: String = ""):
        self.asks.append(SystemAsk(ASK_PICK, msg, title, "", accept))

    def save_file(mut self, msg: Int, title: String, suggested: String):
        self.asks.append(SystemAsk(ASK_SAVE, msg, title, suggested, ""))

    def print_pdf(mut self, msg: Int, pdf: String, job: String):
        self.asks.append(SystemAsk(ASK_PRINT, msg, job, pdf, ""))

    def share(mut self, msg: Int, path: String, title: String = "Share"):
        self.asks.append(SystemAsk(ASK_SHARE, msg, title, path, ""))

    def full_screen(mut self, on: Bool):
        self.asks.append(SystemAsk(ASK_FULLSCREEN, 0, "", "", "1" if on else "0"))

    def haptic(mut self, style: String = "light"):
        self.asks.append(SystemAsk(ASK_HAPTIC, 0, style, "", ""))

    def locate(mut self, msg: Int, why: String = "To show where you are"):
        """Where the phone is, once (mojoui.location): answered with Event(msg, "lat,lon,accuracy", 1) or (why not, 0).
        `why` is what the app says it wants it for (shown by hosts that can say it; the iPhone's own reason is the
        Info.plist's NSLocationWhenInUseUsageDescription)."""
        self.asks.append(SystemAsk(ASK_LOCATE, msg, why, "", ""))

    def open_url(mut self, url: String, msg: Int = 0):
        """A link out with the platform's opener (a page on gitaway.me, tel:, geo:, a wallet pass); `msg` hears "opened" or why not."""
        self.asks.append(SystemAsk(ASK_OPEN_URL, msg, url, "", ""))

    def copy(mut self, msg: Int, text: String):
        """`text` on the system clipboard; `msg` (0: none) hears "copied" or why not."""
        self.asks.append(SystemAsk(ASK_COPY, msg, text, "", ""))

    def schedule_notify(mut self, id: String, title: String, body: String, delay_s: Int, msg: Int = 0):
        """A local notification in `delay_s` seconds (the same `id` replaces one scheduled before): a phone keeps it when the
        app is closed; `msg` hears "scheduled" or why not (desktop hosts and the web don't keep reminders)."""
        self.asks.append(SystemAsk(ASK_NOTIFY, msg, title, body, id.replace("|", "/") + "|" + String(max(delay_s, 0))))

    def cancel_notify(mut self, id: String = ""):
        """Takes back the reminder `id` ("": every one this app scheduled)."""
        self.asks.append(SystemAsk(ASK_UNNOTIFY, 0, "", "", id.replace("|", "/")))

    def take(mut self) -> List[SystemAsk]:
        var out = self.asks^
        self.asks = List[SystemAsk]()
        return out^


def directions(lat: Float64, lon: Float64, label: String = "") -> String:
    """Where a place is, as a link out (RFC 5870's geo: URI, Android's own: "geo:38.71,-9.13?q=38.71,-9.13(Castelo)"). Hosts
    without a geo: opener read it with maps_link (the iPhone's Maps, OpenStreetMap on a desktop and the web)."""
    var at = _deg(lat) + "," + _deg(lon)
    return "geo:" + at + "?q=" + at + ("(" + _query(label) + ")" if label != "" else "")


def directions_to(address: String) -> String:
    """A place by its address, when there are no coordinates ("geo:0,0?q=Praça do Município 21, Lisboa")."""
    return "geo:0,0?q=" + _query(address)


def maps_link(url: String, apple: Bool) -> String:
    """A geo: link as an https one: Apple Maps' (apple=True: it opens the Maps app with directions) or OpenStreetMap's; any
    other link unchanged."""
    if not url.startswith("geo:"):
        return url
    var q = url.find("?q=").or_else(-1)
    var at = String(url[byte=4 : q]) if q >= 0 else String(url[byte=4:])
    var query = String(url[byte = q + 3 :]) if q >= 0 else String("")
    var paren = query.find("(").or_else(-1)
    var name = String(query[byte = paren + 1 : query.byte_length() - 1]) if paren >= 0 and query.endswith(")") else String("")
    var by_address = at == "0,0"
    if apple:
        if by_address:
            return "https://maps.apple.com/?daddr=" + query
        return "https://maps.apple.com/?daddr=" + at + ("&q=" + name if name != "" else "")
    if by_address:
        return "https://www.openstreetmap.org/search?query=" + query
    var comma = at.find(",").or_else(-1)
    var lat = String(at[byte=0:comma]) if comma >= 0 else at
    var lon = String(at[byte = comma + 1 :]) if comma >= 0 else String("")
    return "https://www.openstreetmap.org/?mlat=" + lat + "&mlon=" + lon + "#map=17/" + lat + "/" + lon


def _deg(x: Float64) -> String:
    """Degrees with six decimals (~0.1 m), no grouping."""
    var scale = 1_000_000
    var n = Int(abs(x) * Float64(scale) + 0.5)
    var frac = String(n % scale)
    while frac.byte_length() < 6:
        var frac_new = "0" + frac
        frac = frac_new^
    return ("-" if x < 0 and n != 0 else "") + String(n // scale) + "." + frac


def _query(text: String) -> String:
    """Words for a link's query: percent-encoded except letters, digits and -._~ (UTF-8 bytes one by one)."""
    var hex = "0123456789ABCDEF"
    var out = String("")
    for b in text.as_bytes():
        var c = Int(b)
        if (c >= 48 and c <= 57) or (c >= 65 and c <= 90) or (c >= 97 and c <= 122) or c == 45 or c == 46 or c == 95 or c == 126:
            out += chr(c)
        else:
            out += "%" + String(hex[byte = c // 16 : c // 16 + 1]) + String(hex[byte = c % 16 : c % 16 + 1])
    return out^


def wallet_link(apple: String, google: String) -> String:
    """The wallet link this phone opens (goal 92): Google Wallet's on Android, Apple Wallet's .pkpass elsewhere; the other
    when only one is given; "" when neither is."""
    comptime if is_defined["MOJOUI_ANDROID"]():
        return google if google != "" else apple
    else:
        return apple if apple != "" else google
