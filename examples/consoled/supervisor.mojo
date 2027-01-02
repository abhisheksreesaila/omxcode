# consoled's supervisor: one `max serve` per loaded model, started on demand, unloaded when idle, as the Python daemon
# does it (mxconsole/supervisor.py): the same flags, a free port on 127.0.0.1, the GPU with the most room, the log in
# MXC_HOME/logs/<name>.log, ready when GET /health answers 200. Built on mojoui.process.

from std.sys import CompilationTarget
from std.os import getenv, makedirs
from std.os.path import exists, isdir, join, getsize
from std.os import listdir
from mojoui.process import Process, healthy, file_tail, output
from mojoui.clock import now_ns
from mojoui.json import Json, json_string
from mojoui.utf8 import head, whole_text
from mojoui.log import redact
from mac import mac_memory
from compat import kind_of
from sysinfo import card_gb
from flare.tcp import TcpListener
from flare.net import SocketAddr

comptime DEFAULT_FRACTION = 0.35
comptime MAX_FRACTION = 0.9  # (of a Mac's free memory)
comptime CARD_FRACTION = 0.95  # (of a card: a 7B model in BF16 needs it on a 24 GB one, measured)
comptime KV_HEADROOM = 4 * 1024 * 1024 * 1024
comptime WORK_RESERVE = 6 * 1024 * 1024 * 1024  # (what MAX 26.8 sets aside on a card for its own work while it prepares a model)
comptime CHAT_ROOM = 2 * 1024 * 1024 * 1024  # (the least we ask for the conversations themselves, the KV cache)
comptime MAX_CHATS = 32  # (--max-batch-size: how many answers at once)
comptime MAX_MARGIN = 1024 * 1024 * 1024  # (what MAX keeps free of a GPU share, its memory ledger's margin)
comptime MAX_STEP = 8192  # (MAX's --max-batch-input-tokens when nobody says)
comptime MIN_STEP = 512
comptime MIN_FREE_GPU_MB = 4096
comptime LOG_TAIL_BYTES = 2000
comptime REASON_BYTES = 32_000  # (MAX writes long tracebacks after the line that matters)


comptime UNSET = "\x00unset"  # (getenv's answer for a variable that isn't set at all; "" is set and empty)


@fieldwise_init
struct Gpu(Copyable, Movable):
    var index: Int  # nvidia-smi's (physical) index
    var name: String
    var used_mb: Int
    var total_mb: Int
    var util: Int
    var uuid: String
    var device: Int  # its number among the GPUs CUDA_VISIBLE_DEVICES leaves visible: what `--devices gpu:N` means
    var cap: String  # its CUDA compute capability ("8.6"; "" when nvidia-smi doesn't say): which formats it runs


def parse_smi(text: String) -> List[Gpu]:
    """nvidia-smi's `index,uuid,name,memory.used,memory.total,utilization.gpu[,compute_cap]` lines (csv, no header, no units)."""
    var out = List[Gpu]()
    for line in text.split("\n"):
        var f = String(line).split(",")
        if len(f) < 6:
            continue
        try:
            var i = atol(String(f[0]).strip())
            out.append(Gpu(i, String(String(f[2]).strip()), atol(String(f[3]).strip()), atol(String(f[4]).strip()),
                           atol(String(f[5]).strip()), String(String(f[1]).strip()), i, String(String(f[6]).strip()) if len(f) > 6 else String("")))
        except:
            pass
    return out^


def _uuid_match(list: List[Gpu], entry: String) -> Int:
    """The one GPU whose UUID starts with `entry` (with or without "GPU-"), or -1 (none, or more than one)."""
    var want = entry.lower()
    var found = -1
    for k in range(len(list)):
        var u = list[k].uuid.lower()
        var bare = String(u[byte = 4 :]) if u.startswith("gpu-") else u
        if u.startswith(want) or bare.startswith(want):
            if found >= 0:
                return -1
            found = k
    return found


def visible_gpus(list: List[Gpu], cvd: String, is_set: Bool) -> List[Gpu]:
    """The GPUs CUDA_VISIBLE_DEVICES (`cvd`) leaves visible, in its order, each numbered by its place in it (MAX and
    CUDA renumber visible devices from 0). Unset: every GPU, as nvidia-smi numbers them. CUDA's rules: entries are
    indices or (prefixes of) UUIDs, and the list ends at the first entry that names no GPU or repeats one, so "",
    "-1" or "NoDevBackend" leaves none. (An index is matched to nvidia-smi's, which is PCI bus order; CUDA's own
    default order can differ on a machine with mixed GPUs unless CUDA_DEVICE_ORDER=PCI_BUS_ID: UUIDs are exact. A MIG
    UUID names no GPU here, so the list ends there: fail safe, onto fewer GPUs or the CPU path.)"""
    if not is_set:
        return list.copy()
    var out = List[Gpu]()
    var taken = List[Int]()
    for raw in cvd.split(","):
        var e = String(String(raw).strip())
        var at = -1
        if e == "":
            break
        var digits = True
        for b in e.as_bytes():
            if Int(b) < 48 or Int(b) > 57:
                digits = False
        if digits:
            try:
                var want = atol(e)
                for k in range(len(list)):
                    if list[k].index == want:
                        at = k
            except:
                at = -1
        else:
            at = _uuid_match(list, e)
        if at < 0 or at in taken:
            break
        taken.append(at)
        var g = list[at].copy()
        g.device = len(out)
        out.append(g^)
    return out^


def device_of(list: List[Gpu], index: Int) -> Int:
    """The `--devices gpu:N` number of the GPU nvidia-smi calls `index` (-1: none, the CPU path)."""
    for g in list:
        if g.index == index:
            return g.device
    return -1


def one_card(list: List[Gpu], index: Int) -> Tuple[Int, String]:
    """(the `--devices gpu:N` number, the UUID for its CUDA_VISIBLE_DEVICES) of the card a model goes on. MAX 26.8 prepares
    a model for the card it is given but runs it on card 0, and refuses every other (D-12662): so the model sees its own
    card alone, and that is card 0. A card without a UUID ("[N/A]") keeps its number, among those this program sees."""
    for g in list:
        if g.index == index and g.uuid.startswith("GPU-"):
            return (0, g.uuid.copy())
    return (device_of(list, index), String(""))


def gpus() -> List[Gpu]:
    """nvidia-smi's GPUs that CUDA_VISIBLE_DEVICES leaves visible (none when it isn't there, or none are visible); on a
    Mac its own chip, whose memory is the computer's."""
    var mac = mac_memory()
    if mac[0] != "":
        return [Gpu(0, mac[0], mac[2], mac[1], 0, "", 0, "")]
    var text = output(["nvidia-smi", "--query-gpu=index,uuid,name,memory.used,memory.total,utilization.gpu,compute_cap", "--format=csv,noheader,nounits"], 3000)
    var cvd = getenv("CUDA_VISIBLE_DEVICES", UNSET)
    return visible_gpus(parse_smi(text), cvd, cvd != UNSET)


def gpus_json(list: List[Gpu]) -> String:
    var s = String("[")
    for i in range(len(list)):
        ref g = list[i]
        s += (", " if i > 0 else "") + '{"index": ' + String(g.index) + ', "name": ' + json_string(g.name) + ', "used_mb": ' + String(g.used_mb) + ', "total_mb": ' + String(g.total_mb) + ', "util": ' + String(g.util) + "}"
    return s + "]"


def _read(path: String) -> String:
    """A small text file ("" when it isn't there)."""
    try:
        with open(path, "r") as f:
            return f.read()
    except:
        return ""


def _fraction(text: String) -> Float64:
    try:
        return atof(text)
    except:
        return DEFAULT_FRACTION


def _kernel() -> String:
    """/proc/version ("" where there is none: a Mac)."""
    return _read("/proc/version")


def capture_off(asked: String, ported: Bool, kernel: String) -> Bool:
    """Whether to turn MAX's device graph capture off. It makes serving faster, and the Python daemon turned it off
    everywhere for one reason: it failed under WSL. So: off under WSL and for a ported model (what every port was proved
    with, D-6404), else MAX decides. MXC_GRAPH_CAPTURE says otherwise: 1 leaves it to MAX, 0 turns it off."""
    if asked == "1":
        return False
    return asked == "0" or ported or kernel.lower().find("microsoft").or_else(-1) >= 0


def weights_bytes(path: String) -> Int:
    """A snapshot's weight files (.safetensors, .bin, .gguf; links followed)."""
    var total = 0
    try:
        if not isdir(path):
            return 0
        for name in listdir(path):  # (raw: only sizes)
            if name.endswith(".safetensors") or name.endswith(".bin") or name.endswith(".gguf"):
                total += getsize(join(path, name))
    except:
        pass
    return total


def memory_fraction(weights: Int, total_mb: Int, used_mb: Int = 0) -> String:
    """The share of a card MAX may fill: 0.35, or more when this model needs it (≤ 0.95). MAX 26.8 counts everything on the
    card against the share: what other programs hold (`used_mb`), the weights, and a fixed 6 GB for its own work while it
    prepares the model. What is left is the conversations'. So a share without them leaves nothing, and the start fails."""
    if weights <= 0 or total_mb <= 0:
        return String(DEFAULT_FRACTION)
    var need = (Float64(used_mb) * 1024 * 1024 + Float64(weights) * 1.1 + Float64(WORK_RESERVE) + Float64(CHAT_ROOM)) / (Float64(total_mb) * 1024 * 1024)
    if need <= DEFAULT_FRACTION:
        return String(DEFAULT_FRACTION)
    # (up, to a step of 0.05: MAX prepares a model again for every new share, a minute's wait, and what other programs hold
    # changes by the hour)
    var r = Float64(min(Int(Float64(CARD_FRACTION) * 100 + 0.5), (Int(need * 100 + 0.999) + 4) // 5 * 5)) / 100
    return String(r)


def tight(weights: Int, total_mb: Int, used_mb: Int, share: Float64 = CARD_FRACTION) -> Bool:
    """Too little room for MAX's own fixed 6 GB beside the weights and a small conversation: a small card, a big model, or a
    second model. MAX's other engine (--legacy) measures what the model really takes instead: Qwen2.5-1.5B ran in an 8 GB
    share, where the first one refuses (D-12664)."""
    if weights <= 0 or total_mb <= 0:
        return False
    var least = Float64(used_mb) * 1024 * 1024 + Float64(weights) * 1.05 + Float64(WORK_RESERVE) + Float64(CHAT_ROOM) / 4
    return least > share * Float64(total_mb) * 1024 * 1024


def work_share(weights: Int, total_mb: Int) -> Float64:
    """What a model's own work may take of a card: the share prefill_limits was measured with. Kept apart from
    memory_fraction, which also counts other programs and MAX's reserve: those aren't this model's to fill."""
    if weights <= 0 or total_mb <= 0:
        return DEFAULT_FRACTION
    return min(CARD_FRACTION, max(DEFAULT_FRACTION, (Float64(weights) * 1.1 + Float64(KV_HEADROOM)) / (Float64(total_mb) * 1024 * 1024)))


def mac_fraction(weights: Int, free_mb: Int) -> String:
    """A Mac's --device-memory-utilization. There MAX counts it from the memory free right now, not from the whole chip's,
    and what it leaves after the weights is the conversations' (the KV cache). So: the weights, and half of the rest, up to
    4 GB; the other half is what the work itself needs. A share of the whole, as on a graphics card, fails to start as soon
    as other apps are open."""
    var free = Float64(free_mb) * 1024 * 1024
    if free <= 0:
        return String(DEFAULT_FRACTION)
    var cache = min(Float64(KV_HEADROOM), max(0.0, free - Float64(weights)) / 2)
    return String(Float64(Int(min(MAX_FRACTION, (Float64(weights) + cache) / free) * 100 + 0.5)) / 100)


def mac_free_after(free_mb: Int, total_mb: Int, weights: Int) -> Int:
    """A Mac's free memory once a stopping model's weights are gone; never more than the Mac has."""
    return min(total_mb, free_mb + max(0, weights) // (1024 * 1024))


def mac_too_full(weights: Int, free_mb: Int) -> String:
    """Why a model can't start on this Mac now ("" when it can): it needs its weights and some 2 GB to work in."""
    var need = Float64(weights) / (1024 * 1024) + 2048
    if weights <= 0 or need <= Float64(free_mb):
        return ""
    return ("It needs about " + String(Float64(Int(need / 1024 * 10 + 0.5)) / 10) + " GB of this Mac's memory and " + String(Float64(Int(Float64(free_mb) / 1024 * 10 + 0.5)) / 10)
            + " GB is free. Close some apps, or pick a smaller model.")


def prefill_limits(config: String, weights: Int, fraction: Float64, total_mb: Int) -> Tuple[Int, Int]:
    """(--max-batch-input-tokens, --max-length) for a model from its config.json; 0 leaves that one to MAX.
    On a GPU, MAX 26.8 reads a prompt in steps of up to 8192 tokens. For attention heads of 128 numbers that takes little
    memory. For others (64 in Qwen2.5-0.5B, 256 in Qwen3.5) it builds the whole table, heads x step x context x 4 bytes: 14 GB there, more
    than this model's share, and the start fails after minutes. So the step gets half the room the weights leave, and
    a context that wouldn't fit even with a step of 512 is shortened."""
    try:
        var j = Json.parse(config)
        var c = 0
        if j.get(c, "num_attention_heads") < 0 and j.get(c, "text_config") >= 0:
            c = j.get(c, "text_config")
        var heads = j.number(j.get(c, "num_attention_heads"))
        var context = j.number(j.get(c, "max_position_embeddings"))
        if heads <= 0 or context <= 0 or total_mb <= 0:
            return (0, 0)
        var head = j.number(j.get(c, "head_dim"))
        if head <= 0:
            head = j.number(j.get(c, "hidden_size")) // heads
        if head <= 0 or head == 128:
            return (0, 0)  # (only 128 does without the table; 256 builds it too: Qwen3.5-0.8B asked for 64 GB, measured, D-12671)
        var room = (fraction * Float64(total_mb) * 1024 * 1024 - Float64(weights) * 1.1 - Float64(MAX_MARGIN)) / 2
        if room <= 0:
            return (0, 0)  # (it won't fit anyway: MAX says so)
        var row = Float64(heads) * 4
        if room >= row * Float64(context) * Float64(min(MAX_STEP, context)):
            return (0, 0)
        var step = MAX_STEP
        while step > MIN_STEP and row * Float64(context) * Float64(step) > room:
            step //= 2
        var length = Int(room / (row * Float64(step)))
        return (step, 0 if length >= context else min(context, max(length // 1024 * 1024, 1024)))
    except:
        return (0, 0)


def free_port() raises -> Int:
    var l = TcpListener.bind(SocketAddr.localhost(0))
    var p = Int(l.local_addr().port)
    l.close()
    return p


@fieldwise_init
struct ModelRef(Copyable, Movable):
    var name: String
    var repo_id: String
    var revision: String
    var weights_path: String
    var custom_arch_path: String
    var keep_alive: Int


def _architecture(m: ModelRef) -> String:
    try:
        var j = Json.parse(_read(join(m.weights_path, "config.json")))
        return j.text(j.at(j.get(0, "architectures"), 0))
    except:
        return ""


def _kind(m: ModelRef) -> String:
    """What the model's own config says it is for (compat.kind_of)."""
    return kind_of(_architecture(m), m.repo_id)


def measures(m: ModelRef) -> Bool:
    """A picture model MAX 26.8 gives the engine that measures (serve_engine.mach_worker_gap). These families are served by the
    other one, which needs the limit (MAX's own rules run over its list of models, 26.8; D-12670). Qwen3VLMoe, not Qwen3VL."""
    if _kind(m) != "vision":
        return False
    var arch = _architecture(m)
    for family in ["Qwen3_5", "Gemma4", "Kimi", "Qwen3VLMoe", "Lfm2Vl", "Inkling", "MuseGlimmer", "MuseSpark", "MistralLarge4", "HYV4", "Glm5Next"]:
        if arch.startswith(family):
            return False
    return True


def writes(m: ModelRef) -> Bool:
    """A model that answers in words, one token after another: not one that makes embeddings or pictures. Those read a whole
    batch at once, and MAX's own limit for them (1) is the one their tables are made for."""
    var kind = _kind(m)
    return kind != "embeddings" and kind != "image"


def stored_in_32(path: String) -> Bool:
    """Every float in the snapshot's weights is a 32-bit one (the first file's header says so; the others follow it)."""
    try:
        if not isdir(path):
            return False
        for name in listdir(path):
            if not name.endswith(".safetensors"):
                continue
            with open(join(path, name), "r") as f:
                var size = f.read_bytes(8)
                if len(size) < 8:
                    return False
                var n = 0
                for i in range(8):
                    n |= Int(size[i]) << (8 * i)
                if n <= 0 or n > 64 * 1024 * 1024:  # (not a header)
                    return False
                var j = Json.parse(whole_text(f.read_bytes(n)))
                var found = False
                for k in range(j.size(0)):
                    if j.key(0, k) == "__metadata__":
                        continue
                    var kind = j.text(j.get(j.at(0, k), "dtype"))
                    if kind == "F32":
                        found = True
                    elif kind.startswith("F") or kind.startswith("BF"):
                        return False
                return found
    except:
        pass
    return False


def size_of(path: String) -> Int:
    try:
        return getsize(path) if exists(path) else 0
    except:
        return 0


def why_in(log: String) -> String:
    """The line of a server's log that says why it ended: the first error that isn't about the crash itself, else the last
    line; without MAX's clock, at most 300 bytes, ending as a sentence, secrets masked."""
    if log.find("CUDA_ERROR_OUT_OF_MEMORY").or_else(-1) >= 0 or log.find("Memory manager cannot satisfy").or_else(-1) >= 0:
        return "the graphics card has too little free memory for it. Stop another model, or pick a smaller one."
    var best = String("")
    var crash = String("")
    var last = String("")
    for raw in log.split("\n"):
        var l = String(raw.strip())
        if l == "":
            continue
        last = l
        var at = max(l.find("Error: ").or_else(-1), max(l.find("ERROR: ").or_else(-1), l.find("error: ").or_else(-1)))
        if at < 0 or l.find("Exception in ASGI").or_else(-1) >= 0:
            continue
        if l.find("Worker crashed").or_else(-1) >= 0:
            crash = l
        elif best == "":
            best = l
    var out = best if best != "" else (crash if crash != "" else last)
    var clock = out.find(" ERROR: ").or_else(-1)  # ("06:17:34.331 ERROR: …", MAX's; "LLVM ERROR: …" keeps its name)
    if clock > 0 and out.find(":").or_else(-1) < clock:
        var said = String(out[byte = clock + 8 :])  # (ascii: what it was found by)
        out = said
    out = redact(out, [getenv("MXC_ADMIN_KEY"), getenv("HF_TOKEN")])  # (it goes to whoever asked, on the network too)
    if out.byte_length() > 299:
        out = head(out, 297) + "…"
    return out + ("" if out == "" or out.endswith(".") or out.endswith("…") else ".")


struct Child(Movable):
    var name: String
    var proc: Process
    var port: Int
    var gpu: Int
    var ready: Bool
    var started_ns: Int
    var ready_ns: Int
    var in_flight: Int
    var keep_alive: Int
    var log_from: Int  # where this start begins in its log
    var weights: Int

    def __init__(out self, name: String, var proc: Process, port: Int, gpu: Int, keep_alive: Int, log_from: Int, weights: Int = 0):
        self.name = name
        self.proc = proc^
        self.port = port
        self.gpu = gpu
        self.ready = False
        self.started_ns = now_ns()
        self.ready_ns = 0
        self.in_flight = 0
        self.keep_alive = keep_alive
        self.log_from = log_from
        self.weights = weights

    def base(self) -> String:
        return "http://127.0.0.1:" + String(self.port)


struct Supervisor(Movable):
    var home: String
    var max_cmd: String
    var idle_override: Int
    var children: List[Child]
    var stopping: List[Child]  # (sent SIGTERM; killed by sweep after the grace, never waited on under the lock)
    var last_error: String
    var why: Dict[Int, String]  # a server that ended by itself, by its port: the line of its log that says why (stop() leaves none)
    var gpu_cache: List[Gpu]
    var gpu_at: Int
    var apps_cache: String
    var apps_at: Int

    def __init__(out self, home: String, max_cmd: String, idle_override: Int):
        self.home = home
        self.max_cmd = max_cmd
        self.idle_override = idle_override
        self.children = List[Child]()
        self.stopping = List[Child]()
        self.last_error = ""
        self.why = Dict[Int, String]()
        self.gpu_cache = List[Gpu]()
        self.gpu_at = 0
        self.apps_cache = ""
        self.apps_at = 0

    def apps(mut self) -> String:
        """What each process holds on the cards (sysinfo.card_gb reads it), kept 5 s like gpus(); "" on a Mac or without a card."""
        if CompilationTarget.is_macos() or len(self.gpus()) == 0:
            return ""
        if self.apps_at == 0 or now_ns() - self.apps_at > 5_000_000_000:
            self.apps_cache = output(["nvidia-smi", "--query-compute-apps=pid,used_memory", "--format=csv,noheader,nounits"], 3000)
            self.apps_at = now_ns()
        return self.apps_cache.copy()

    def read_again(mut self):
        """A model came or went: the next look at the cards asks nvidia-smi, not the kept answer."""
        self.gpu_at = 0
        self.apps_at = 0

    def gpus(mut self) -> List[Gpu]:
        """nvidia-smi's answer, kept 5 s (it takes ~50 ms to 3 s; callers hold the daemon's lock)."""
        if self.gpu_at == 0 or now_ns() - self.gpu_at > 5_000_000_000:
            self.gpu_cache = gpus()
            self.gpu_at = now_ns()
        return self.gpu_cache.copy()

    def log_path(self, name: String) -> String:
        try:
            makedirs(self.home + "/logs", exist_ok=True)
        except:
            pass
        return self.home + "/logs/" + name + ".log"

    def find(self, name: String) -> Int:
        for i in range(len(self.children)):
            if self.children[i].name == name:
                return i
        return -1

    def pick_gpu(self, list: List[Gpu]) -> Int:
        """The GPU with fewest of our models, then most free memory (one nearly full is skipped when another has room)."""
        if len(list) == 0:
            return -1
        var best = -1
        var best_key = Int.MAX
        var best_free = -1
        var any_roomy = False
        for g in list:
            if g.total_mb - g.used_mb >= MIN_FREE_GPU_MB:
                any_roomy = True
        for g in list:
            var free = g.total_mb - g.used_mb
            if any_roomy and free < MIN_FREE_GPU_MB:
                continue
            var ours = 0
            for k in range(len(self.children)):
                if self.children[k].gpu == g.index:
                    ours += 1
            if ours < best_key or (ours == best_key and free > best_free):
                best = g.index
                best_key = ours
                best_free = free
        return best

    def command(self, m: ModelRef, port: Int, device: Int, total_mb: Int, free_mb: Int = -1, mac: Bool = CompilationTarget.is_macos()) -> List[String]:
        """The `max serve` argv; `device` is the GPU's number among those the child sees, -1 for none."""
        var cmd = List[String]()
        for part in self.max_cmd.split(" "):
            var w = String(part)
            if w != "":
                cmd.append(w)
        cmd += ["serve", "--port", String(port), "--served-model-name", m.name]
        if capture_off(getenv("MXC_GRAPH_CAPTURE"), m.custom_arch_path != "", _kernel()):
            cmd.append("--no-device-graph-capture")
        if device >= 0:
            cmd += ["--devices", "gpu:" + String(device)]
        var frac = getenv("MXC_GPU_MEMORY_FRACTION")
        var weights = weights_bytes(m.weights_path)
        var asked = frac != ""
        var used_mb = max(0, total_mb - free_mb) if free_mb >= 0 else 0
        if not asked:
            frac = mac_fraction(weights, max(0, free_mb)) if mac else memory_fraction(weights, total_mb, used_mb)
        cmd += ["--device-memory-utilization", frac]
        if device >= 0 and not mac and writes(m):
            # MAX prepares a device graph for every number of answers at once, up to 512 unless told: on a 24 GB card that
            # filled the card, and the first question crashed the model (measured, D-12661). The engine that measures
            # (--legacy, and the one MAX gives most picture models) finds its own number, and refuses one that is too big (D-12668).
            if tight(weights, total_mb, used_mb, _fraction(frac)):
                cmd.append("--legacy")
            elif not measures(m):
                cmd += ["--max-batch-size", String(MAX_CHATS)]
        elif device >= 0 and not mac and _kind(m) == "embeddings" and stored_in_32(m.weights_path):
            # MAX 26.8 takes 16 bits on a card and then refuses these weights ("different dtypes"): BERT and MPNet, measured (D-12666)
            cmd += ["--quantization-encoding", "float32"]
        if device >= 0 and m.weights_path != "" and not mac:  # (measured on NVIDIA; a Mac's MAX has no such table)
            var limits = prefill_limits(_read(join(m.weights_path, "config.json")), weights, _fraction(frac) if asked else work_share(weights, total_mb), total_mb)
            if limits[0] > 0:
                cmd += ["--max-batch-input-tokens", String(limits[0])]
            if limits[1] > 0:
                cmd += ["--max-length", String(limits[1])]
        if m.custom_arch_path != "":
            cmd += ["--custom-architectures", m.custom_arch_path]
        if m.weights_path != "" and isdir(m.weights_path):
            cmd += ["--model-path", m.weights_path]
        else:
            cmd += ["--model-path", m.repo_id]
            if m.revision != "":
                cmd += ["--huggingface-model-revision", m.revision]
        return cmd^

    def child_env(self, card: String = "") -> List[String]:
        """MAX_SERVE_HOST, and the environment of the install `max` runs from: when MXC_MAX is <env>/bin/max, that env is
        CONDA_PREFIX and its bin comes first on PATH; this process's own pixi/conda variables never leak into it (MAX
        finds its kernels through them: another env's MAX fails with "failed to resolve built-in kernel package paths").
        `card` (a GPU's UUID) is the only one this child sees (one_card)."""
        var env: List[String] = ["MAX_SERVE_HOST=127.0.0.1", "CONDA_DEFAULT_ENV=", "CONDA_SHLVL=", "PIXI_PROJECT_ROOT=", "PIXI_PROJECT_MANIFEST=",
                                 "PIXI_ENVIRONMENT_NAME=", "PIXI_IN_SHELL=", "PIXI_PROJECT_NAME=", "MXC_ADMIN_KEY="]
        var first = String(self.max_cmd.split(" ")[0])
        var at = first.find("/bin/max").or_else(-1)
        if at > 0 and first.endswith("/bin/max"):
            var prefix = String(first[byte = : at])
            env.append("CONDA_PREFIX=" + prefix)
            if exists(prefix + "/share/max"):
                env.append("MODULAR_HOME=" + prefix + "/share/max")  # (what that env's activation sets; MAX's kernels)
            env.append("PATH=" + prefix + "/bin:" + getenv("PATH"))
        else:
            env.append("CONDA_PREFIX=")
        if card != "":
            env.append("CUDA_VISIBLE_DEVICES=" + card)
        if getenv("MAX_SERVE_METRIC_RECORDING_METHOD") == "":
            # each `max serve` opens a page of statistics on port 8001: the second model found it taken and ended (D-12672).
            # This app counts for itself.
            env.append("MAX_SERVE_METRIC_RECORDING_METHOD=NOOP")
        return env^

    def ensure(mut self, m: ModelRef) raises -> Int:
        """The model's child (started when it isn't running): its index. Doesn't wait for it to be ready."""
        var i = self.find(m.name)
        if i >= 0:
            if self.children[i].proc.running():
                self.children[i].proc.touch()
                return i
            self.ended(i)  # (before the next sweep: whoever waits for it still hears why)
        var list = self.gpus()
        for k in range(len(self.stopping)):  # (Restart: the one that is going still holds its card for a moment, and isn't another program)
            var mb = Int(max(0.0, card_gb(self.apps(), self.stopping[k].proc.pid)) * 1024)
            for j in range(len(list)):
                if list[j].index == self.stopping[k].gpu:
                    list[j].used_mb = max(0, list[j].used_mb - mb)
        var gpu = self.pick_gpu(list)
        var total = 0
        var free = 0
        for g in list:
            if g.index == gpu:
                total = g.total_mb
                free = g.total_mb - g.used_mb
        if CompilationTarget.is_macos() and gpu >= 0:
            for k in range(len(self.stopping)):  # (a Mac doesn't say what each program holds: its weights, at least)
                free = mac_free_after(free, total, self.stopping[k].weights)
            var full = mac_too_full(weights_bytes(m.weights_path), free)
            if full != "":
                raise Error(m.name + " can't start. " + full)
        var place = one_card(list, gpu)
        var port = free_port()
        if port in self.why:
            _ = self.why.pop(port)  # (another server's, long gone)
        if self.last_error.startswith(m.name + " exited"):
            self.last_error = ""  # (an earlier crash of this model isn't the reason this start fails, if it does)
        var keep = self.idle_override if self.idle_override > 0 else m.keep_alive
        var log_from = size_of(self.log_path(m.name))
        var p = Process.start(self.command(m, port, place[0], total, free), self.log_path(m.name), self.child_env(place[1]))
        self.children.append(Child(m.name, p^, port, gpu, keep, log_from, weights_bytes(m.weights_path)))
        self.read_again()
        return len(self.children) - 1

    def check_ready(mut self, i: Int) -> Bool:
        """Ready yet? (One quick /health probe while starting.)"""
        if self.children[i].ready:
            return True
        if healthy(self.children[i].base() + "/health", 150):
            self.children[i].ready = True
            self.children[i].ready_ns = now_ns()
            self.children[i].proc.touch()  # (idle from now: a start longer than keep_alive isn't reaped on its first ready sweep)
        return self.children[i].ready

    def stop(mut self, name: String) -> Bool:
        """SIGTERM now; sweep() finishes it (SIGKILL after 10 s): the caller holds the daemon's lock."""
        var i = self.find(name)
        if i < 0:
            return False
        var c = self.children.pop(i)
        c.proc.begin_stop()
        self.stopping.append(c^)
        return True

    def stop_all_now(mut self):
        """At exit: every child told to stop, then waited for, 6 s in all (then SIGKILL): less than the 10 s the app gives this
        daemon (Companion.stop), or a slow model would outlive both."""
        while len(self.children) > 0:
            var c = self.children.pop()
            c.proc.begin_stop()
            self.stopping.append(c^)
        var until = now_ns() + 6_000_000_000
        while len(self.stopping) > 0:
            var p = self.stopping.pop()
            _ = p.proc.stop(max(50, (until - now_ns()) // 1_000_000))

    def sweep(mut self):
        """Forget children that ended; unload ready ones idle past their keep_alive (none in flight)."""
        var i = 0
        while i < len(self.children):
            if not self.children[i].ready and self.children[i].proc.running():
                _ = self.check_ready(i)  # (a start finishes between requests too)
            ref c = self.children[i]
            if not c.proc.running():
                self.ended(i)
                continue
            if c.ready and c.in_flight == 0 and c.keep_alive > 0 and c.proc.idle_ms() > c.keep_alive * 1000:
                var gone = self.children.pop(i)
                gone.proc.begin_stop()
                self.stopping.append(gone^)
                continue
            i += 1
        var k = 0
        while k < len(self.stopping):
            if self.stopping[k].proc.finish_stop(10_000):
                _ = self.stopping.pop(k)
                self.read_again()
            else:
                k += 1

    def ended(mut self, i: Int):
        """Forget child `i`, whose process has ended by itself, and keep why."""
        ref c = self.children[i]
        self.last_error = c.name + " exited (" + String(c.proc.code) + "): " + file_tail(c.proc.log, LOG_TAIL_BYTES)
        var said = why_in(file_tail(c.proc.log, REASON_BYTES, c.log_from))
        self.why[c.port] = said if said != "" else "MAX ended without saying why."
        _ = self.children.pop(i)
        self.read_again()

    def state(mut self, name: String) -> String:
        var i = self.find(name)
        if i < 0:
            return "cold"
        return "ready" if self.check_ready(i) else "starting"
