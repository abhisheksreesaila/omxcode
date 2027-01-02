# Which models run here (goal 108 M4): compat.judge on 26.8's own architecture list (tests/fixtures/compat/max-26.8.json,
# `max list --json`, trimmed to the designs named here) and on what the Hub answered on 2026-12-30 for real models
# (hub.json). The answers expected were written by hand from MAX 26.8's source. Offline.
#   scripts/mojo_flare.sh build -I examples/consoled tests/test_compat.mojo -o build/test_compat
from mojoui.json import Json
from mojoui.hf import quant_of, weight_bytes
from compat import judge, judge_files, encoding_of, cap_of, kind_of, Machine
from search import _own_format


def check(ok: Bool, what: String) raises:
    if not ok:
        raise Error(what)


def text_of(path: String) raises -> String:
    with open(path, "r") as f:
        return f.read()


def main() raises:
    var cat = Json.parse(text_of("tests/fixtures/compat/max-26.8.json"))
    var hub = Json.parse(text_of("tests/fixtures/compat/hub.json"))
    var m3090 = Machine(True, "RTX 3090", cap_of("8.6"), 23.5, 24.0)
    var b200 = Machine(True, "B200", cap_of("10.0"), 170.0, 180.0)
    var r5090 = Machine(True, "RTX 5090", cap_of("12.0"), 31.0, 32.0)
    var none = Machine(False, "this computer", 0, 40.0, 64.0)
    check(m3090.cap == 86 and b200.cap == 100 and cap_of("[N/A]") == 0, "cap_of")
    var n = 0
    for i in range(hub.size(0)):
        var h = hub.at(0, i)
        var c = hub.get(h, "config")
        var q = quant_of(hub, c)
        var params = hub.number(hub.get(hub.get(h, "safetensors"), "total"))
        var by = hub.get(hub.get(h, "safetensors"), "parameters")
        var bytes = 0
        var dtypes = String("")
        for k in range(hub.size(by)):
            bytes += weight_bytes(hub.number(hub.at(by, k)), hub.key(by, k), q[1])
            dtypes += hub.key(by, k) + " "
        var arch = hub.text(hub.at(hub.get(c, "architectures"), 0))
        var enc = encoding_of(q[0], q[1], dtypes, hub.get(h, "gguf") >= 0)
        var id = hub.text(hub.get(h, "id"))
        var want = hub.get(h, "want")
        for w in range(hub.size(want)):
            var on = hub.key(want, w)
            var m = m3090.copy() if on == "3090" else (b200.copy() if on == "b200" else (r5090.copy() if on == "5090" else none.copy()))
            var v = judge(cat, arch, enc, params, bytes, m)
            var expected = hub.text(hub.at(want, w))
            print(id, "on", on, "->", v.fit if v.fit != "" else "unknown", "|", v.why)
            check((v.fit if v.fit != "" else "unknown") == expected, id + " on " + on + ": got " + v.fit + ", want " + expected)
            check(v.fit == "ok" or v.why != "", id + ": a verdict without a reason")
            n += 1
        if hub.get(h, "gb") >= 0:  # (the size of its weight files on the Hub)
            var real = hub.real(hub.get(h, "gb"))
            check(abs(Float64(bytes) / 1e9 - real) < real * 0.12, id + ": sized " + String(Float64(bytes) / 1e9) + " GB, its files are " + String(real))
    check(n >= 20, "only " + String(n) + " verdicts")
    # the add-on said by name when it's missing; nothing claimed when MAX hasn't answered
    var v = judge_files(Json.parse("{\"LlamaForCausalLM\": {}}"), "Qwen3ForCausalLM", "bfloat16", m3090)
    check(v.fit == "addon" and v.why.find("max-contrib").or_else(-1) >= 0, "the missing add-on: " + v.why)
    var bare = Json.parse('{"Qwen3ForCausalLM": {"example_repo_ids": ["Qwen/Qwen3-Embedding-0.6B"], "supported_encodings": ["bfloat16"]}}')
    check(judge_files(bare, "Qwen3ForCausalLM", "bfloat16", m3090).fit == "addon", "without the add-on, Qwen3 is only an embedding design")
    check(judge_files(bare, "Qwen3ForCausalLM", "bfloat16", m3090, embeds=True).fit == "ok", "and an embedding model still runs")
    check(judge_files(Json.parse("{}"), "Qwen3ForCausalLM", "bfloat16", m3090).fit == "", "no list yet")
    # what isn't known stays not known when memory is short, and is never called supported (Neon's review)
    var busy = Machine(True, "RTX 3090", 86, 8.0, 24.0)
    var fp8 = judge(cat, "Qwen3ForCausalLM", "float8_e4m3fn", 8_000_000_000, 8_200_000_000, busy)
    check(fp8.fit == "untested" and not fp8.listed, "FP8 with 8 GB free: " + fp8.fit)
    var bf16 = judge(cat, "Qwen3ForCausalLM", "bfloat16", 8_000_000_000, 16_400_000_000, busy)
    check(bf16.fit == "no" and bf16.listed and bf16.why.find("nothing else running").or_else(-1) >= 0, "BF16 with 8 GB free: " + bf16.why)
    var big = judge(cat, "Qwen3ForCausalLM", "float8_e4m3fn", 80_000_000_000, 80_000_000_000, busy)
    check(big.fit == "no" and not big.listed, "FP8 far too big: " + big.fit)
    # MAX's own device table (config_enums.py _SUPPORTED_DEVICES), and a GPU older than BF16
    var f16 = Json.parse('{"LlamaForCausalLM": {"example_repo_ids": ["a/b"], "supported_encodings": ["float16", "bfloat16", "float4_e2m1fnx2"]}}')
    check(judge_files(f16, "LlamaForCausalLM", "float16", none).fit == "format" and judge_files(cat, "LlamaForCausalLM", "float16", none).fit == "format", "FP16 without a GPU")
    check(judge_files(f16, "LlamaForCausalLM", "mxfp4", none).fit == "format", "MXFP4 without a GPU")
    check(judge_files(f16, "LlamaForCausalLM", "bfloat16", Machine(True, "T4", 75, 15.0, 16.0)).fit == "untested", "BF16 on a T4")
    # MAX's own examples, their pages not read: gpt-oss may be FP4, so nothing is said; Llama's plain weights are plain
    check(_own_format(cat, "GptOssForCausalLM") == "", "gpt-oss's format isn't guessed")
    # packed formats: the weights' type decides, not the bits
    check(encoding_of("compressed-tensors", 8, "I8 BF16", False) == "?compressed-tensors", "INT8 isn't FP8")
    check(encoding_of("fbgemm_fp8", 0, "F8_E4M3 BF16", False) == "float8_e4m3fn" and encoding_of("modelopt", 0, "F8_E4M3", False) == "float8_e4m3fn", "FP8 by its weights")
    # the sidebar's kinds (examples/console/data.mojo KINDS): each one is reached, in that file's own words
    var kinds: List[Tuple[String, String, String]] = [
        ("Qwen2ForCausalLM", "Qwen/Qwen2.5-0.5B-Instruct", "chat"), ("LlamaForCausalLM", "HuggingFaceTB/SmolLM2-1.7B-Instruct", "chat"),
        ("Qwen2ForCausalLM", "Qwen/Qwen2.5-Coder-1.5B-Instruct", "coder"), ("Qwen2_5_VLForConditionalGeneration", "Qwen/Qwen2.5-VL-3B-Instruct", "vision"),
        ("InternVLChatModel", "OpenGVLab/InternVL3-1B-Instruct", "vision"), ("MPNetForMaskedLM", "sentence-transformers/all-mpnet-base-v2", "embeddings"),
        ("Qwen3ForCausalLM", "Qwen/Qwen3-Embedding-0.6B", "embeddings"), ("BertModel", "sentence-transformers/all-MiniLM-L6-v2", "embeddings"),
        ("Qwen3VLMoeForConditionalGeneration", "Qwen/Qwen3-VL-30B-A3B-Instruct", "vision"), ("Qwen3_5ForConditionalGeneration", "Qwen/Qwen3.5-4B", "vision"),
        ("Gemma4ForConditionalGeneration", "google/gemma-4-E4B-it", "vision"), ("KimiK25ForConditionalGeneration", "moonshotai/Kimi-K2.5", "vision"),
        ("Lfm3AudioForConditionalGeneration", "LiquidAI/LFM3-Audio", "chat"), ("T5ForConditionalGeneration", "google/t5", "chat"),
        ("ZImagePipeline", "Tongyi-MAI/Z-Image-Turbo", "image"), ("", "", "chat")]
    for k in kinds:
        check(kind_of(k[0], k[1]) == k[2], k[1] + " is " + k[2] + ", not " + kind_of(k[0], k[1]))
    print("compat: ok,", n, "verdicts")
