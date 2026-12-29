# mojoui.applink: the link a web page opens an app with ("Open in omxplorer", robotics round 2, Z1): <scheme>://open?hf=<owner>/<name>, a
# dataset on the Hugging Face Hub by its name, and &episode=<n>, the episode to show. Nothing else: whoever wrote the page wrote the
# link, so it can't name a path, a server or a revision, and what isn't exactly this is refused in words, with nothing asked of the
# network or the disk. The desktop hands it over as a word of the command line (linux/install.sh.in registers the scheme).
#
#   var word = link_argument("omxplorer")            # the link the window was started with, or ""
#   if is_app_link(word, "omxplorer"): …             # it's this app's, good or bad: never look for a file of that name
#   var l = app_link(word, "omxplorer")              # raises, or l.repo ("lerobot/droid_100") and l.episode (-1: none)

from mojoui.files import file_name
from mojoui.hfdataset import dataset_link
from mojoui.shared import arguments

comptime LONGEST = 300  # an owner and a name are 96 letters each at most


@fieldwise_init
struct AppLink(Copyable, Movable):
    var repo: String  # owner/name on the Hub
    var episode: Int  # -1: none asked for


def is_app_link(text: String, scheme: String) -> Bool:
    """Whether `text` is in the app's own scheme (which has no case), whatever it says after it."""
    return text.lower().startswith(scheme + ":")


def _episode(text: String) -> Int:
    """The number in 1 to 9 digits, or -1."""
    if not 1 <= text.byte_length() <= 9:
        return -1
    var n = 0
    for b in text.as_bytes():
        if not 48 <= Int(b) <= 57:
            return -1
        n = n * 10 + Int(b) - 48
    return n


def app_link(text: String, scheme: String) raises -> AppLink:
    """What the link names. Raises for anything but the one form it may have; the words never repeat the link's own."""
    var no = "it isn't a link this app takes: " + scheme + "://open?hf=owner/name"
    if text.byte_length() > LONGEST or not is_app_link(text, scheme):
        raise Error(no)
    var rest = String(text[byte = scheme.byte_length() + 1 :])
    if not rest.startswith("//open?"):
        raise Error(no)
    var repo = String("")
    var episode = -1
    for part in String(rest[byte=7:]).split("&"):
        var p = String(part)
        if p.startswith("hf=") and repo == "":
            var name = String(p[byte=3:])
            try:
                var l = dataset_link("hf://" + name)
                repo = l.repo if l.revision == "" and l.repo == name else String("")  # (the name itself: no datasets/ before it, no @revision)
            except:
                pass
            if repo == "":
                raise Error(no)
        elif p.startswith("episode=") and episode < 0:
            episode = _episode(String(p[byte=8:]))
            if episode < 0:
                raise Error(no)
        else:
            raise Error(no)
    if repo == "":
        raise Error(no)
    return AppLink(repo, episode)


def link_argument_in(words: List[String], scheme: String) -> String:
    """The first of `words` after the program's own name in the app's scheme, or "". Never on a Python host (its words are its own)."""
    for w in words:
        if w.endswith(".py") or file_name(w).startswith("python"):
            return ""
    for i in range(1, len(words)):
        if is_app_link(words[i], scheme):
            return words[i]
    return ""


def link_argument(scheme: String) -> String:
    """The link the window was started with, or "" (see link_argument_in)."""
    return link_argument_in(arguments(), scheme)
