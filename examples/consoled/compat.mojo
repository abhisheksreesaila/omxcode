# Will this model run on this machine's MAX? One judge for the search and the pull (goal 108 M4, D-10803). Four
# questions, in the order a "no" is final: does MAX have the model's design, can it read the file format, does that
# format run on this GPU, does it fit in memory. Every answer but "ok" carries its reason in plain words. What hasn't
# been checked is "untested", never "ok".
#
# The format rules are MAX 26.8's own: pipelines/modeling/config_enums.py (_SUPPORTED_DEVICES: GGUF's q4 and q6 run on
# the CPU only, FP8 and FP4 on a GPU only), _entrypoints/cli/quantize.py (NVFP4 and MXFP8 on NVIDIA sm_10x / sm_12x),
# each architecture's supported_encodings (`max list --json`).

from mojoui.json import Json

comptime OK = "ok"  # runs, with room
comptime TIGHT = "tight"  # runs, little memory left for long chats
comptime NO = "no"  # too big for this machine
comptime PORT = "port"  # MAX doesn't have this design
comptime FORMAT = "format"  # MAX can't use these files on this GPU
comptime ADD_ON = "addon"  # MAX has it in an add-on that isn't installed
comptime UNTESTED = "untested"  # MAX lists it; nobody has shown it works on this kind of GPU
comptime UNKNOWN = ""  # not enough is known to say

# Moved to MAX's community add-on in 26.8 (its release notes): without max-contrib, `max serve` doesn't have them.
comptime ADDON = ["Qwen3ForCausalLM", "Qwen3MoeForCausalLM", "Gemma3ForCausalLM", "Gemma3ForConditionalGeneration"]


struct Verdict(Copyable, Movable):
    var fit: String
    var why: String
    var listed: Bool  # MAX has this design in this format on this kind of machine (a "no" may only be about size)

    def __init__(out self, fit: String, why: String, listed: Bool = False):
        self.fit = fit
        self.why = why
        self.listed = listed or fit == OK or fit == TIGHT


@fieldwise_init
struct Machine(Copyable, Movable):
    """What the model would run on: the roomiest GPU (`cap` its CUDA compute capability × 10, RTX 3090 86; 0 unknown),
    or the RAM when there is no GPU."""

    var gpu: Bool
    var name: String
    var cap: Int
    var free_gb: Float64
    var total_gb: Float64


def cap_of(text: String) -> Int:
    """nvidia-smi's compute_cap ("8.6") × 10; 0 when it isn't a number."""
    try:
        return Int(atof(String(text.strip())) * 10 + 0.5)
    except:
        return 0


def encoding_of(quant: String, bits: Int, dtypes: String, gguf: Bool) -> String:
    """MAX's name for the files' format, or, for one MAX has no name for, "?" and the format's own name."""
    var q = quant.lower()
    if gguf:
        return "gguf"
    if q == "gptq":
        return "gptq"
    if q == "mxfp4":
        return "mxfp4"
    if q == "fp8" or (q in ["modelopt", "compressed-tensors", "fbgemm_fp8"] and dtypes.upper().find("F8_E4M3").or_else(-1) >= 0):
        return "float8_e4m3fn"
    if q == "modelopt" and bits == 4:
        return "float4_e2m1fnx2"
    if q != "":
        return "?" + q
    var d = dtypes.upper()
    if d.find("F8_E4M3").or_else(-1) >= 0:
        return "float8_e4m3fn"
    if d.find("BF16").or_else(-1) >= 0:
        return "bfloat16"
    if d.find("F16").or_else(-1) >= 0:
        return "float16"
    if d.find("F32").or_else(-1) >= 0:
        return "float32"
    return ""


def format_name(encoding: String) -> String:
    """A format as people know it."""
    if encoding.startswith("?"):
        return String(encoding[byte = 1 :]).upper()
    if encoding == "float8_e4m3fn":
        return "FP8"
    if encoding == "float4_e2m1fnx2":
        return "NVFP4"
    if encoding == "gguf" or encoding == "gptq" or encoding == "mxfp4":
        return encoding.upper()
    return encoding


def _lists(cat: Json, arch: String, encoding: String) -> Bool:
    var e = cat.get(cat.get(0, arch), "supported_encodings")
    for k in range(cat.size(e)):
        if cat.text(cat.at(e, k)) == encoding:
            return True
    return False


def needs_gb(params: Int, bytes: Int) -> Float64:
    """GPU memory to serve it: the weights and a fifth more, plus 1 GB (-1: size unknown). The weights are the files'
    own size when known, else two bytes a parameter."""
    var gb = Float64(bytes) / 1e9 if bytes > 0 else (Float64(params) * 2 / 1e9 if params > 0 else -1.0)
    return -1.0 if gb < 0 else gb * 1.2 + 1.0


def _embeddings_only(cat: Json, arch: String) -> Bool:
    """MAX lists `arch`, but only to make embeddings: every example it gives is an embedding model. Qwen3ForCausalLM is
    MAX's name for both, and without the add-on only the embedding one is there."""
    var ids = cat.get(cat.get(0, arch), "example_repo_ids")
    for k in range(cat.size(ids)):
        if cat.text(cat.at(ids, k)).lower().find("embedding").or_else(-1) < 0:
            return False
    return cat.size(ids) > 0


def _gb(x: Float64) -> String:
    var tenths = Int(x * 10 + 0.5)
    return String(tenths // 10) + "." + String(tenths % 10)


def judge_files(cat: Json, arch: String, encoding: String, m: Machine, embeds: Bool = False) -> Verdict:
    """Design, format and GPU: everything but the memory. "ok" here means only that nothing rules it out."""
    if encoding == "gguf":
        return Verdict(FORMAT, "These are GGUF files. MAX runs GGUF's 4-bit formats on the processor only, so omxconsole doesn't use them. "
                       + "Look for the same model as safetensors.")
    if arch == "":
        return Verdict(UNKNOWN, "Its page doesn't say which design it is, so omxconsole can't tell if MAX has it.")
    if cat.size(0) == 0:
        return Verdict(UNKNOWN, "MAX hasn't said yet which designs it has. After a first start or an update that takes up to a minute: search again shortly.")
    if cat.get(0, arch) < 0 or (not embeds and _embeddings_only(cat, arch)):
        if arch in materialize[ADDON]():
            return Verdict(ADD_ON, "MAX keeps " + arch + " in its community add-on, which isn't installed. Install max-contrib beside MAX, then try again.")
        return Verdict(PORT, "MAX doesn't have this design (" + arch + ").")
    if encoding == "":
        return Verdict(UNKNOWN, "Its page doesn't say what format its files are in.")
    if encoding.startswith("?"):
        return Verdict(FORMAT, "MAX can't read " + format_name(encoding) + " files. Look for the original version of this model.")
    if encoding == "float16" and not m.gpu:
        return Verdict(FORMAT, "FP16 files need a GPU, and this machine has none MAX can use.")
    if encoding == "mxfp4" and not m.gpu:
        return Verdict(FORMAT, "MXFP4 files need a GPU, and this machine has none MAX can use.")
    if encoding == "mxfp4":
        if not _lists(cat, arch, "float4_e2m1fnx2"):
            return Verdict(FORMAT, "MAX can't run the MXFP4 version of this design. Look for the original version, stored as BF16.")
        return Verdict(UNTESTED, "MAX lists MXFP4 for this design, but its notes name AMD GPUs for that format. Not tested on "
                       + m.name + ". A version stored as BF16 (its page says so) is the safer choice, if it fits.")
    if not _lists(cat, arch, encoding):
        if encoding == "float16" and _lists(cat, arch, "bfloat16"):
            return Verdict(UNTESTED, "Its files are FP16, an older format; MAX lists BF16 for this design. It may convert them; not tested.")
        return Verdict(FORMAT, "MAX has this design, but not in " + format_name(encoding) + ". Look for the original version of this model.")
    if encoding == "float4_e2m1fnx2":
        if not m.gpu:
            return Verdict(FORMAT, "NVFP4 files need a GPU, and this machine has none MAX can use.")
        if m.cap > 0 and m.cap < 100:
            return Verdict(FORMAT, "NVFP4 files need an NVIDIA Blackwell GPU, and " + m.name + " is not one.")
        if m.cap < 100 or m.cap >= 120:
            return Verdict(UNTESTED, "NVFP4 needs a Blackwell GPU. MAX runs it on the data-center ones; not tested on " + m.name + ".")
    if encoding == "float8_e4m3fn":
        if not m.gpu:
            return Verdict(FORMAT, "FP8 files need a GPU, and this machine has none MAX can use.")
        if m.cap < 100:
            return Verdict(UNTESTED, "MAX lists FP8 for this design, but not which GPUs it works on. Not tested on " + m.name + ".")
    if encoding == "gptq" and not m.gpu:
        return Verdict(FORMAT, "GPTQ files need a GPU, and this machine has none MAX can use.")
    if encoding == "gptq":
        return Verdict(UNTESTED, "MAX lists GPTQ for this design, on one GPU. omxconsole hasn't tested it.")
    if encoding == "bfloat16" and m.gpu and m.cap > 0 and m.cap < 80:
        return Verdict(UNTESTED, m.name + " is older than the BF16 format these files use. Not tested on it.")
    return Verdict(OK, "")


def judge(cat: Json, arch: String, encoding: String, params: Int, bytes: Int, m: Machine, embeds: Bool = False) -> Verdict:
    """The whole answer. A design or format that rules it out is said before its size; too big is said before untested."""
    var v = judge_files(cat, arch, encoding, m, embeds)
    if v.fit == PORT or v.fit == FORMAT or v.fit == ADD_ON:
        return v^
    var need = needs_gb(params, bytes)
    if need < 0:
        return Verdict(UNKNOWN, v.why if v.why != "" else "Its page doesn't say how big it is.")
    if need > m.free_gb:
        var why = "Needs about " + _gb(need) + " GB; " + _gb(m.free_gb) + " GB of " + m.name + "'s memory is free now."
        if need <= m.total_gb * 0.9:
            if v.fit != OK:
                return v^  # (it could fit; whether it runs is what isn't known)
            why += " It would fit with nothing else running."
        return Verdict(NO, why, listed=v.fit == OK)
    if v.fit != OK:
        return v^
    if need > m.free_gb * 0.8:
        return Verdict(TIGHT, "Needs about " + _gb(need) + " of the " + _gb(m.free_gb) + " GB free: long chats, or many at once, may not fit.")
    return Verdict(OK, "")


def kind_of(arch: String, repo: String) -> String:
    """What a model is for, in the app's own words (examples/console/data.mojo KINDS), from its architecture and its name:
    the sidebar groups by it. A model that sees is a vision model even when it also chats; a coder says so in its name."""
    var a, r = arch.lower(), repo.lower()
    if a.startswith("bert") or a.startswith("xlmroberta") or "formaskedlm" in a or "embedding" in r or "-embed" in r:
        return "embeddings"
    if "pipeline" in a:
        return "image"
    for w in ["internvl", "idefics", "llava", "pixtral", "mllama"]:
        if String(w) in a:
            return "vision"
    # (…ForConditionalGeneration is transformers' name for a chat model with another sense: sight in all of MAX's but the
    # audio ones; T5 and BART wear it too, and read only words)
    if "forconditionalgeneration" in a and "audio" not in a and not a.startswith("t5") and not a.startswith("bart"):
        return "vision"
    if "coder" in r or "codestral" in r or "starcoder" in r or "codellama" in r:
        return "coder"
    return "chat"
