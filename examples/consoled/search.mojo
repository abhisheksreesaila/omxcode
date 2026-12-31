# /admin/search?q=: the curated models and MAX's catalog (MXC_HOME/max_catalog.json), each with its size estimate and
# whether it runs here (compat.mojo: MAX has its design, reads its files on this GPU, and it fits the roomiest GPU, or
# the RAM, now), with the reason when it doesn't (goal 108 M4). A query also asks the Hugging Face Hub
# (mojoui.hf, goal 55): its models follow the local matches, sized from the Hub's own figures; offline, a warning says so.

from std.os.path import exists
from mojoui.json import Json, json_string
from supervisor import gpus
from views import num, rnd
from learn import read_text
from mojoui.hf import hub_search, hub_ref
from compat import Machine, Verdict, judge, encoding_of, needs_gb, cap_of, format_name, OK, TIGHT, NO, PORT, FORMAT, ADD_ON

comptime CURATED = ["qwen2.5-0.5b", "qwen2.5-1.5b", "qwen2.5-3b", "smollm2-1.7b", "llama3.2-1b", "all-minilm-l6"]
comptime CURATED_REPOS = ["Qwen/Qwen2.5-0.5B-Instruct", "Qwen/Qwen2.5-1.5B-Instruct", "Qwen/Qwen2.5-3B-Instruct", "HuggingFaceTB/SmolLM2-1.7B-Instruct", "meta-llama/Llama-3.2-1B-Instruct", "sentence-transformers/all-MiniLM-L6-v2"]
comptime CURATED_ARCHS = ["Qwen2ForCausalLM", "Qwen2ForCausalLM", "Qwen2ForCausalLM", "LlamaForCausalLM", "LlamaForCausalLM", "BertModel"]  # (their config.json's: MAX's examples needn't name them)
comptime CURATED_PARAMS = [-1, -1, -1, -1, -1, 22713728]  # (where the name doesn't say)


@fieldwise_init
struct Entry(Copyable, Movable):
    var id: String
    var repo: String
    var arch: String  # "" when the catalog doesn't name one
    var params: Int  # -1: unknown
    var curated: Bool
    var bytes: Int  # its weights' size from the Hub (-1: from params, 2 bytes each)
    var encoding: String  # its files' format in MAX's words (compat.encoding_of; "" not known)
    var hub: Bool  # found on the Hub, not in MAX's own list


def params_from_name(repo: String) -> Int:
    """The largest NUMBER[bBmM] in the name not inside a word: 0.5B → 5e8, 360M → 3.6e8 (-1: none)."""
    var b = repo.as_bytes()
    var best = -1.0
    var i = 0
    while i < len(b):
        var c = Int(b[i])
        var prev_ok = i == 0 or not (_word(Int(b[i - 1])) or Int(b[i - 1]) == 46)
        if c >= 48 and c <= 57 and prev_ok:
            var j = i
            var dot = False
            while j < len(b) and ((Int(b[j]) >= 48 and Int(b[j]) <= 57) or (Int(b[j]) == 46 and not dot and j + 1 < len(b) and Int(b[j + 1]) >= 48 and Int(b[j + 1]) <= 57)):
                if Int(b[j]) == 46:
                    dot = True
                j += 1
            if j < len(b):
                var u = Int(b[j])
                var after_ok = j + 1 >= len(b) or not _alnum(Int(b[j + 1]))
                if (u == 66 or u == 98 or u == 77 or u == 109) and after_ok:
                    try:
                        var v = atof(String(repo[byte = i : j])) * (1e9 if u == 66 or u == 98 else 1e6)
                        best = max(best, v)
                    except:
                        pass
            i = j
            continue
        i += 1
    return Int(best) if best > 0 else -1


def _alnum(c: Int) -> Bool:
    return (c >= 48 and c <= 57) or (c >= 65 and c <= 90) or (c >= 97 and c <= 122)


def _word(c: Int) -> Bool:
    return _alnum(c) or c == 95


def memory() -> Tuple[String, Machine]:
    """(the memory JSON, the machine a model would run on) from the roomiest GPU, else /proc/meminfo."""
    var list = gpus()
    if len(list) > 0:
        var best = 0
        for i in range(len(list)):
            if list[i].total_mb - list[i].used_mb > list[best].total_mb - list[best].used_mb:
                best = i
        var free = Float64(list[best].total_mb - list[best].used_mb) / 1024
        return ('{"basis": "gpu", "name": ' + json_string(list[best].name) + ', "free_gb": ' + num(rnd(free, 1)) + ', "total_gb": '
                + num(rnd(Float64(list[best].total_mb) / 1024, 1)) + "}", Machine(True, list[best].name, cap_of(list[best].cap), free, Float64(list[best].total_mb) / 1024))
    var avail = 0.0
    var total = 0.0
    for line in read_text("/proc/meminfo").split("\n"):
        var parts = String(line).split()
        if len(parts) >= 2:
            try:
                if parts[0] == "MemAvailable:":
                    avail = Float64(atol(parts[1])) / 1048576
                elif parts[0] == "MemTotal:":
                    total = Float64(atol(parts[1])) / 1048576
            except:
                pass
    return ('{"basis": "ram", "name": "system RAM (no NVIDIA GPU found)", "free_gb": ' + num(rnd(avail, 1)) + ', "total_gb": ' + num(rnd(total, 1)) + "}", Machine(False, "this computer", 0, avail, total))


def verdict_of(e: Entry, cat: Json, m: Machine) -> Verdict:
    """A model MAX lists itself, its page not read: its design is MAX's own word, its format what MAX runs the design in,
    when that's plain weights only."""
    if not e.hub and e.encoding == "" and e.arch != "":
        return judge(cat, e.arch, _own_format(cat, e.arch), e.params, e.bytes, m, e.repo.lower().find("embedding").or_else(-1) >= 0)
    return judge(cat, e.arch, e.encoding, e.params, e.bytes, m, e.repo.lower().find("embedding").or_else(-1) >= 0)


def _own_format(cat: Json, arch: String) -> String:
    """bfloat16 (else float32) when MAX runs the design in it, "" when it also runs it in FP8 or FP4: its examples can be
    either (gpt-oss's own release is MXFP4)."""
    var e = cat.get(cat.get(0, arch), "supported_encodings")
    var out = String("")
    for k in range(cat.size(e)):
        var one = cat.text(cat.at(e, k))
        if one == "float8_e4m3fn" or one == "float4_e2m1fnx2":
            return ""
        if one == "bfloat16" or (one == "float32" and out == ""):
            out = one
    return out


def named_format(repo: String) -> String:
    """The format a repo's name gives away, for one the Hub wasn't asked about ("" when it doesn't)."""
    var n = repo.lower()
    if n.find("gguf").or_else(-1) >= 0:
        return "gguf"
    if n.find("nvfp4").or_else(-1) >= 0:
        return "float4_e2m1fnx2"
    if n.find("fp8").or_else(-1) >= 0:
        return "float8_e4m3fn"
    if n.find("gptq").or_else(-1) >= 0:
        return "gptq"
    if n.find("awq").or_else(-1) >= 0:
        return "?awq"
    return ""


def row(e: Entry, v: Verdict, suggestions: String = "[]") -> String:
    """`supported`: true when MAX has its design and format on this kind of machine (`fit` says whether it's small
    enough), false when it hasn't, null when nobody knows."""
    var size = Float64(e.bytes) / 1e9 if e.bytes > 0 else (-1.0 if e.params < 0 else Float64(e.params) * 2 / 1e9)
    var est = needs_gb(e.params, e.bytes)
    var supported = "true" if v.listed else ("false" if v.fit == PORT or v.fit == FORMAT or v.fit == ADD_ON else "null")
    return ('{"id": ' + json_string(e.id) + ', "repo_id": ' + json_string(e.repo) + ', "source": ' + ('"hf"' if e.hub else '"max"') + ', "architecture": '
            + (json_string(e.arch) if e.arch != "" else "null") + ', "params": ' + (String(e.params) if e.params >= 0 else "null")
            + ', "size_gb": ' + (num(rnd(size, 2)) if size >= 0 else "null") + ', "est_vram_gb": ' + (num(rnd(est, 1)) if est >= 0 else "null")
            + ', "format": ' + (json_string(format_name(e.encoding)) if e.encoding != "" else "null")
            + ', "supported": ' + supported + ', "fit": ' + (json_string(v.fit) if v.fit != "" else "null") + ', "why": ' + json_string(v.why)
            + ', "suggestions": ' + suggestions + "}")


def search_json(q: String, home: String) raises -> String:
    var query = String(q.strip())
    var linked = hub_ref(query)
    if linked != "":  # (a pasted huggingface.co link searches for the model it names; one naming no model stays as typed)
        query = linked
    var warnings = List[String]()
    var catalog_text = read_text(home + "/max_catalog.json")
    var pool = List[Entry]()
    var seen = List[String]()
    var arch_of = Dict[String, String]()
    var cat_names = List[String]()
    var cat = Json.parse(catalog_text if catalog_text != "" else String("{}"))
    if catalog_text != "":
        for a in range(cat.size(0)):
            var name = cat.key(0, a)
            cat_names.append(name)
            var ids = cat.get(cat.at(0, a), "example_repo_ids")
            for k in range(cat.size(ids)):
                var r = cat.text(cat.at(ids, k)).lower()
                if r not in arch_of:
                    arch_of[r] = name
    else:
        warnings.append("omxconsole is still asking MAX which models it runs, or MAX isn't installed. Search again in a minute.")
    for i in range(len(materialize[CURATED]())):
        var repo = String(materialize[CURATED_REPOS]()[i])
        pool.append(Entry(String(materialize[CURATED]()[i]), repo, arch_of.get(repo.lower(), String(materialize[CURATED_ARCHS]()[i])), max(params_from_name(repo), Int(materialize[CURATED_PARAMS]()[i])), True, -1, "float32" if String(materialize[CURATED]()[i]) == "all-minilm-l6" else "bfloat16", False))  # (each one's weights, as its page says)
        seen.append(repo.lower())
    if catalog_text != "":
        var order = cat_names.copy()
        sort(order)
        for name in order:
            for a in range(cat.size(0)):
                if cat.key(0, a) != name:
                    continue
                var ids = cat.get(cat.at(0, a), "example_repo_ids")
                for k in range(cat.size(ids)):
                    var r = cat.text(cat.at(ids, k))
                    if r.lower() in seen:
                        continue
                    seen.append(r.lower())
                    pool.append(Entry(r, r, name, params_from_name(r), False, -1, named_format(r), False))
    var mem = memory()
    var m = mem[1].copy()
    var picked = List[Int]()
    if query == "":
        for i in range(len(pool)):
            if pool[i].curated:
                picked.append(i)
    else:
        var tokens = query.lower().split()
        var exact = List[Int]()
        var cur = List[Int]()
        var rest = List[Int]()
        for i in range(len(pool)):
            var hay = (pool[i].id + " " + pool[i].repo + " " + pool[i].arch).lower()
            var all_in = True
            for t in tokens:
                if hay.find(String(t)).or_else(-1) < 0:
                    all_in = False
            if not all_in:
                continue
            if pool[i].id.lower() == query.lower():
                exact.append(i)
            elif pool[i].curated:
                cur.append(i)
            else:
                rest.append(i)
        for i in exact:
            picked.append(i)
        for i in cur:
            picked.append(i)
        for i in rest:
            picked.append(i)
        if len(picked) > 20:
            picked.resize(20, 0)
        try:  # the Hub's matches after the local ones (most downloaded first)
            for h in hub_search(query, limit=20):
                if h.id.lower() in seen:  # (MAX's own example, or a curated one: its page knows its format and size)
                    for i in range(len(pool)):
                        if pool[i].repo.lower() == h.id.lower():
                            var said = encoding_of(h.quant, h.quant_bits, h.dtypes, h.gguf)
                            pool[i].encoding = said if said != "" else pool[i].encoding
                            pool[i].params = h.params if h.params > 0 else pool[i].params
                            pool[i].bytes = h.bytes if h.bytes > 0 else pool[i].bytes
                    continue
                if len(picked) >= 30:
                    continue
                seen.append(h.id.lower())
                pool.append(Entry(h.id, h.id, h.arch if h.arch != "" else arch_of.get(h.id.lower(), ""), h.params if h.params > 0 else params_from_name(h.id), False,
                                  h.bytes if h.bytes > 0 else -1, encoding_of(h.quant, h.quant_bits, h.dtypes, h.gguf), True))
                picked.append(len(pool) - 1)
        except e:
            warnings.append("Couldn't search Hugging Face (" + String(e) + "): showing local matches only.")
    var results = String("[")
    for k in range(len(picked)):
        ref e = pool[picked[k]]
        var sugg = String("[]")
        var v = verdict_of(e, cat, m)
        if v.fit == NO or v.fit == FORMAT:  # (up to three that do run here, to pick instead)
            var most = needs_gb(e.params, e.bytes)
            sugg = "["
            var n = 0
            for i in range(len(pool)):
                ref c = pool[i]
                if n >= 3:
                    break
                if c.repo == e.repo or c.params < 0 or (most >= 0 and needs_gb(c.params, c.bytes) >= most) or verdict_of(c, cat, m).fit != OK:
                    continue
                var size = Float64(c.bytes) / 1e9 if c.bytes > 0 else Float64(c.params) * 2 / 1e9
                sugg += (", " if n > 0 else "") + '{"id": ' + json_string(c.id) + ', "repo_id": ' + json_string(c.repo) + ', "architecture": ' + (json_string(c.arch) if c.arch != "" else "null")
                sugg += ', "params": ' + String(c.params) + ', "size_gb": ' + num(rnd(size, 2)) + ', "est_vram_gb": ' + num(rnd(needs_gb(c.params, c.bytes), 1)) + "}"
                n += 1
            sugg += "]"
        results += (", " if k > 0 else "") + row(e, v, sugg)
    results += "]"
    var w = String("[")
    for i in range(len(warnings)):
        w += (", " if i > 0 else "") + json_string(warnings[i])
    return '{"query": ' + json_string(query) + ', "memory": ' + mem[0] + ', "results": ' + results + ', "warnings": ' + w + "]}"
