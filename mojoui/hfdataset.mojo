# mojoui.hfdataset: a dataset on the Hugging Face Hub, opened from its link with only the parts that are needed (robotics round 2, L2).
# Its files are fetched by HTTP range with the system's curl (mojoui.rangefetch), so the app needs no TLS library (mojoui.hf, for
# models, does); a Parquet file is its footer and the columns asked for.
#
#   if is_hub_link(text): …                                 # hf://owner/name, hf://owner/name@revision, https://huggingface.co/datasets/owner/name
#   var d = HubDataset(dataset_link(text), "meta", ctl)      # d.repo, d.sha, d.folder, d.listed (the files under meta/)
#   d.want("meta/info.json"); d.fetch(ctl)                   # the whole file, at d.folder + "/meta/info.json"
#   d.footers(files, ctl); d.want_columns(file, names); d.fetch(ctl)
#   hub_file(d.folder + "/videos/a.mp4")                     # Optional[HubFile]: .repo, .sha, .name, .address() (a file of a kept dataset)
#   HubDataset(hub_file(path).value())                       # that dataset again, asking the Hub nothing
#
# Where: omxplorer's own cache, <cache>/hub/<owner>--<name>/<commit>/…, laid out as the dataset is. Never the Hugging Face cache: files
# with holes there would be taken for whole ones by every other program. Safe to delete.
#
# `main` is asked for once and kept (<owner>--<name>/main holds its commit), so opening a dataset again asks nobody anything. A link that
# says @main asks again: that's how to get a newer version. HF_TOKEN, when set, is sent to the Hub alone.

from std.os.path import isfile
from omxcore import JobCtl
from omxcore.parquet import _read_footer, _subtree_end
from omxcore.thrift import ThriftReader
from mojoui import libc
from mojoui.clipcut import cache_home
from mojoui.files import private_write
from mojoui.http import uri_component
from mojoui.json import Json
from mojoui.rangefetch import RangeStore, Source, encoded, inside
from mojoui.shared import away, environment

comptime HUB = "https://huggingface.co"
comptime HOSTS = ["huggingface.co/", "www.huggingface.co/", "hf.co/"]
comptime TAIL = 320 << 10  # a Parquet file's end, asked for before its footer's length is known (DROID's footers are 255 KB)
comptime MOST_FILES = 1000  # the Hub's own page of a listing
comptime MOST_LISTING = 4 << 20
comptime MOST_FOOTER = 64 << 20
comptime MOST_GROUPS = 20_000  # a Parquet file's row groups (a LeRobot file has one, or one an episode)


@fieldwise_init
struct HubLink(Copyable, Movable):
    var repo: String  # owner/name
    var revision: String  # "": main, as it was when it was first opened


def hub_base() -> String:
    """The Hub, or the stand-in a test puts in its place (MOJOUI_HF_BASE, as in mojoui.hf)."""
    return environment("MOJOUI_HF_BASE", HUB)


def _hub_rest(text: String) -> String:
    """What follows the host of an address on the Hub ("": it isn't one)."""
    var s = String(text.strip())
    var low = s.lower()
    var at = 8 if low.startswith("https://") else (7 if low.startswith("http://") else 0)
    for h in materialize[HOSTS]():
        if String(low[byte=at:]).startswith(String(h)):
            return String(s[byte = at + String(h).byte_length() :])
    return ""


def is_hub_link(text: String) -> Bool:
    """Text that means something on the Hub (dataset_link says whether it's a dataset)."""
    return String(text.strip()).lower().startswith("hf://") or _hub_rest(text) != ""


def _name_ok(part: String) -> Bool:
    """An owner's or a dataset's name by the Hub's own rules: letters, digits, - _ . ; none of - . at an end, no -- or .."""
    if part == "" or part.byte_length() > 96 or "--" in part or ".." in part:
        return False
    for b in part.as_bytes():
        var c = Int(b)
        if not ((48 <= c <= 57) or (65 <= c <= 90) or (97 <= c <= 122) or c == 45 or c == 46 or c == 95):
            return False
    return not (part.startswith("-") or part.startswith(".") or part.endswith("-") or part.endswith("."))


def _revision_ok(r: String) -> Bool:
    for part in r.split("/"):
        if not _name_ok(String(part)):
            return False
    return r.byte_length() <= 200


def _parts(path: String) -> List[String]:
    var out = List[String]()
    for p in path.split("/"):
        out.append(String(p))
    return out^


def dataset_link(text: String) raises -> HubLink:
    """The dataset a link names. Raises, in words, for anything else on the Hub or a name that can't be one."""
    var s = String(text.strip())
    var rest = _hub_rest(s)
    if rest != "":
        for mark in ["#", "?"]:
            var cut = rest.find(mark).or_else(-1)
            if cut >= 0:
                var before = String(rest[byte=:cut])
                rest = before
        if not rest.lower().startswith("datasets/"):
            raise Error("that page isn't a dataset: a dataset's address is https://huggingface.co/datasets/owner/name")
        var name = String(rest[byte=9:].rstrip("/"))
        rest = name
    else:
        rest = String(s[byte=5:].rstrip("/").removeprefix("datasets/"))
    var revision = String("")
    var parts = _parts(rest)
    if _hub_rest(s) != "":
        if len(parts) > 3 and parts[2] == "tree" and parts[3] != "main":
            revision = parts[3]
        while len(parts) > 2:
            _ = parts.pop()
    else:
        var at = rest.find("@").or_else(-1)
        if at >= 0:
            revision = String(rest[byte = at + 1 :])
            if revision == "":
                raise Error("nothing after the @: hf://owner/name@revision")
            parts = _parts(String(rest[byte=:at]))
    if len(parts) != 2 or not _name_ok(parts[0]) or not _name_ok(parts[1]):
        raise Error("that isn't a dataset's name: hf://owner/name, or https://huggingface.co/datasets/owner/name")
    if revision != "" and not _revision_ok(revision):
        raise Error("that isn't a revision: a branch, a tag or a commit")
    return HubLink(parts[0] + "/" + parts[1], revision)


def hub_home() -> String:
    return cache_home() + "/hub"


def _commit(s: String) -> Bool:
    if s.byte_length() != 40:
        return False
    for ch in s.as_bytes():
        var b = Int(ch)
        if not (48 <= b <= 57 or 97 <= b <= 102):
            return False
    return True


@fieldwise_init
struct HubFile(Copyable, Movable):
    """A file of a dataset kept here from the Hub, whether or not it has been fetched."""

    var repo: String
    var sha: String
    var name: String  # its path in the dataset ("": the dataset's own folder)

    def address(self) -> String:
        """Where the Hub has it, at this commit."""
        return hub_base() + "/datasets/" + self.repo + "/resolve/" + self.sha + "/" + encoded(self.name)


def hub_file(path: String) -> Optional[HubFile]:
    """The Hub's file a path under hub_home() stands for; None for any other path."""
    for home in [hub_home(), libc.realpath(hub_home())]:
        if home == "" or not path.startswith(home + "/"):
            continue
        var parts = String(path[byte = home.byte_length() + 1 :]).split("/", 2)
        if len(parts) < 2 or not _commit(String(parts[1])):
            return None
        var name = String(parts[2]) if len(parts) > 2 else String("")
        var both = String(parts[0]).split("--")
        if len(both) != 2 or not _name_ok(String(both[0])) or not _name_ok(String(both[1])) or (name != "" and not inside(name)):
            return None
        return HubFile(String(both[0]) + "/" + String(both[1]), String(parts[1]), name)
    return None


struct HubDataset(Movable):
    var repo: String
    var sha: String  # the commit everything is read at
    var folder: String
    var listed: List[String]  # the files under the folder asked for, by name
    var store: RangeStore

    def __init__(out self, link: HubLink, under: String, ctl: JobCtl = JobCtl()) raises:
        """The dataset's commit, and which files it has under `under`: from the cache when they are known."""
        if away():
            raise Error("This copy doesn't open datasets from a link: use omxplorer on your own machine")
        self.repo = link.repo
        var top = hub_home() + "/" + link.repo.replace("/", "--")
        self.sha = link.revision if _commit(link.revision) else String("")
        if link.revision == "":
            try:
                self.sha = String(open(top + "/main", "r").read().strip())
            except:
                pass
        self.folder = ""
        self.listed = List[String]()
        var asked = RangeStore(top)
        if not _commit(self.sha):
            var j = Json.parse(asked.text(_source(link.repo, ""), hub_base() + "/api/datasets/" + link.repo + "/revision/" + uri_component(link.revision if link.revision != "" else String("main"))
                                          + "?expand%5B%5D=sha", MOST_LISTING, ctl))
            self.sha = j.text(j.get(0, "sha"))
            if not _commit(self.sha):
                raise Error("Hugging Face: " + link.repo + " has no commit")
            if link.revision == "" or link.revision == "main":
                if not private_write(top + "/main", self.sha):
                    raise Error("can't write in " + top)
        self.folder = top + "/" + self.sha
        self.store = RangeStore(self.folder)
        self.store.requests += asked.requests
        self.store.bytes += asked.bytes
        self._list(under, ctl)

    def __init__(out self, file: HubFile) raises:
        """The kept dataset a file belongs to, at the commit it was opened at. Asks nobody anything."""
        if away():
            raise Error("This copy doesn't open datasets from a link: use omxplorer on your own machine")
        self.repo = file.repo
        self.sha = file.sha
        self.folder = hub_home() + "/" + file.repo.replace("/", "--") + "/" + file.sha
        self.listed = List[String]()
        self.store = RangeStore(self.folder)

    def _source(self) -> Source:
        return _source(self.repo, self.sha)

    def _api(self, what: String) -> String:
        return hub_base() + "/api/datasets/" + self.repo + "/" + what + "/" + self.sha

    def _list(mut self, under: String, ctl: JobCtl) raises:
        """The files under a folder and their sizes; kept beside the dataset's files once read."""
        var kept = self.folder + "/listed-" + under + ".json"
        var text = String("")
        if isfile(kept):
            text = open(kept, "r").read()
        else:
            text = self.store.text(self._source(), self._api("tree") + "/" + encoded(under) + "?recursive=true&limit=" + String(MOST_FILES), MOST_LISTING, ctl)
        var j = Json.parse(text)
        if j.size(0) >= MOST_FILES:  # (a full page, folders counted as the Hub counts them: there may be a next one)
            raise Error("Hugging Face: " + self.repo + " has " + String(MOST_FILES) + " files and folders or more in " + under + "/: that isn't read")
        self._sizes(j, under + "/")
        if not isfile(kept) and not private_write(kept, text):
            raise Error("can't write in " + self.folder)

    def _sizes(mut self, j: Json, under: String) raises:
        for i in range(j.size(0)):
            var f = j.at(0, i)
            if j.text(j.get(f, "type")) != "file":
                continue
            var name = j.text(j.get(f, "path"))
            if not name.startswith(under) or not inside(name):
                raise Error("Hugging Face: " + self.repo + " has a file whose name leaves its folder")
            self.store.expect(name, j.number(j.get(f, "size"), -1))
            self.listed.append(name)
        sort(self.listed)

    def want(mut self, file: String, most: Int = 256 << 20) raises:
        """The whole file, unless it's longer than `most`."""
        if self.store.size(file) > most:
            raise Error("Hugging Face: " + self.repo + "'s " + file + " is " + String(self.store.size(file) // 1_000_000) + " MB: too big for what it should be")
        self.store.want_all(file)

    def find(mut self, file: String, ctl: JobCtl = JobCtl()) raises:
        """A file outside what was listed: the Hub is asked for its size, once."""
        if self.store.size(file) >= 0:
            return
        var before = len(self.listed)
        self._sizes(Json.parse(self.store.text(self._source(), self._api("paths-info"), MOST_LISTING, ctl, "paths=" + uri_component(file))), file)
        if self.store.size(file) < 0 or len(self.listed) != before + 1:
            raise Error("Hugging Face: " + self.repo + " has no " + file)

    def fetch(mut self, ctl: JobCtl = JobCtl()) raises:
        self.store.fetch(self._source(), ctl)

    def footers(mut self, files: List[String], ctl: JobCtl = JobCtl()) raises:
        """The footers of these Parquet files (what they hold, and where)."""
        for f in files:
            var n = self.store.size(f)
            if n < 12:
                raise Error("Hugging Face: " + self.repo + "'s " + f + " isn't a Parquet file")
            self.store.want(f, max(n - TAIL, 0), n)
        self.fetch(ctl)
        for f in files:
            self.store.want(f, self._footer_at(f)[0], self.store.size(f))
        self.fetch(ctl)  # (the longer ones' rest: usually nothing)

    def _footer_at(self, file: String) raises -> Tuple[Int, Int]:
        """Where a Parquet file's footer starts, and its length."""
        var n = self.store.size(file)
        var end = self.store.part(file, n - 8, n)
        var length = Int(end[0]) | (Int(end[1]) << 8) | (Int(end[2]) << 16) | (Int(end[3]) << 24)
        if end[4] != 80 or end[5] != 65 or end[6] != 82 or end[7] != 49 or not 0 < length <= min(n - 12, MOST_FOOTER):
            raise Error("Hugging Face: " + self.repo + "'s " + file + " isn't a Parquet file")
        return (n - 8 - length, length)

    def want_columns(mut self, file: String, columns: List[String], ctl: JobCtl = JobCtl()) raises:
        """The bytes of these columns of a Parquet file whose footer is here (a name it hasn't is passed over). They are the ones
        omxcore's read_parquet(path, columns) reads: the same parser says where they are."""
        var at = self._footer_at(file)
        var data = self.store.part(file, at[0], at[0] + at[1])
        var r = ThriftReader(Int(data.unsafe_ptr()), len(data))
        var footer = _read_footer(r)
        _ = len(data)  # (keep-alive: read by address)
        var wanted = List[Bool]()  # (one a leaf, as a row group lists its columns)
        var i = 1
        while i < len(footer.leaves):
            var end = _subtree_end(file, footer.leaves, i, 0)
            var yes = footer.leaves[i].name in columns
            for k in range(i, end):
                if footer.leaves[k].children == 0:
                    wanted.append(yes)
            i = end
        self.store.want(file, 0, 4)  # (its first four bytes: a reader looks at them)
        ctl.check()
        if len(footer.groups) > MOST_GROUPS:
            raise Error("Hugging Face: " + self.repo + "'s " + file + " is in " + String(len(footer.groups)) + " row groups: more than " + String(MOST_GROUPS) + " aren't read")
        for ref group in footer.groups:
            if len(group) != len(wanted):
                raise Error("Hugging Face: " + self.repo + "'s " + file + " has a row group that isn't like its columns")
            for c in range(len(group)):
                if not wanted[c] or group[c].size <= 0:
                    continue
                ref m = group[c]
                var lo = m.dict_off if 0 < m.dict_off < m.data_off else m.data_off
                if lo < 4 or m.size > at[0] - lo:
                    raise Error("Hugging Face: " + self.repo + "'s " + file + " has a column outside the file")
                self.store.want(file, lo, lo + m.size)


def _source(repo: String, sha: String) -> Source:
    return Source(hub_base() + "/datasets/" + repo + "/resolve/" + sha + "/", environment("HF_TOKEN"), "Hugging Face")
