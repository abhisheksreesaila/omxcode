# CUDA_VISIBLE_DEVICES when consoled picks a GPU for `max serve`: only the listed GPUs (indices or UUIDs, CUDA's
# rules: the list stops at the first entry that names no GPU; empty, "-1" or "NoDevBackend" means none), and the
# chosen GPU passed as its number among the visible ones (MAX/CUDA renumber them from 0). None visible serves
# exactly as a machine without a GPU does (no --devices). The port sandbox keeps the variable. Offline.
#   scripts/mojo_flare.sh build -I examples/consoled tests/test_gpu_visible.mojo -o build/test_gpu_visible
from learn import safetensors_total
from supervisor import Gpu, parse_smi, visible_gpus, device_of, one_card, writes, Supervisor, ModelRef, capture_off, prefill_limits, memory_fraction, tight, mac_free_after, mac_too_full, stored_in_32
from sandbox import scrub
from sysinfo import card_gb, parent_of
from std.os import makedirs
from std.ffi import external_call

comptime SMI = """0, GPU-950714f3-1dcb-82c4-6f0b-241024860932, NVIDIA GeForce RTX 3090, 60, 24576, 0
1, GPU-2b0cad02-4be1-3933-8210-861d920e6f28, NVIDIA GeForce RTX 3090, 2913, 24576, 6
2, GPU-77aa0000-0000-0000-0000-000000000002, NVIDIA GeForce RTX 3090, 10, 24576, 0
"""


def check(ok: Bool, what: String) raises:
    if not ok:
        raise Error(what)


def indices(list: List[Gpu]) -> String:
    var s = String("")
    for g in list:
        s += String(g.index) + ">" + String(g.device) + " "
    return s


def value_of(cmd: List[String], flag: String) -> String:
    for i in range(len(cmd) - 1):
        if cmd[i] == flag:
            return cmd[i + 1]
    return "none"


def devices_arg(cmd: List[String]) -> String:
    return value_of(cmd, "--devices")


def main() raises:
    var all = parse_smi(SMI)
    check(len(all) == 3 and all[1].uuid == "GPU-2b0cad02-4be1-3933-8210-861d920e6f28" and all[1].used_mb == 2913, "parse_smi")
    check(indices(all) == "0>0 1>1 2>2 ", "physical order: " + indices(all))
    # compute_cap, the GPU's generation, when nvidia-smi is asked for it (goal 108); without it, "" (not known)
    var one = parse_smi("0, GPU-1, NVIDIA GeForce RTX 3090, 60, 24576, 0, 8.6")
    check(len(one) == 1 and one[0].cap == "8.6" and all[0].cap == "", "compute_cap")
    # MAX's device graph capture is left on, except where it was seen to fail (goal 108)
    check(not capture_off("", False, "7.2.15-1-omarchy"), "plain Linux leaves graph capture to MAX")
    check(capture_off("", False, "5.15.90.1-microsoft-standard-WSL2"), "off under WSL")
    check(capture_off("", True, "7.2.15"), "off for a ported model")
    check(not capture_off("1", True, "x-Microsoft-x") and capture_off("0", False, "7.2.15"), "MXC_GRAPH_CAPTURE decides")
    # small attention heads: MAX 26.8 builds the whole attention table, heads x step x context x 4 bytes, so the step shrinks
    # to fit half the room this model's share leaves (found on a 3090: Qwen2.5-0.5B asked 14.3 GB at the default 8192)
    var q05 = '{"num_attention_heads": 14, "hidden_size": 896, "max_position_embeddings": 32768}'
    var a = prefill_limits(q05, 988097824, 0.35, 24576)
    check(a[0] == 1024 and a[1] == 0, "Qwen2.5-0.5B: " + String(a[0]) + ", " + String(a[1]))
    var l1 = prefill_limits('{"num_attention_heads": 32, "hidden_size": 2048, "head_dim": 64, "max_position_embeddings": 131072}', 2471645608, 0.35, 24576)
    check(l1[0] == 512 and l1[1] == 38912, "Llama 3.2 1B, whose context can't fit: " + String(l1[0]) + ", " + String(l1[1]))
    var nested = prefill_limits('{"text_config": ' + q05 + "}", 988097824, 0.35, 24576)
    check(nested[0] == 1024 and nested[1] == 0, "the text part of a model that also sees")
    var q3 = prefill_limits('{"num_attention_heads": 16, "hidden_size": 1024, "head_dim": 128, "max_position_embeddings": 40960}', 1503300328, 0.35, 24576)
    check(q3[0] == 0 and q3[1] == 0, "heads of 128 keep MAX's own step")
    var wide = prefill_limits('{"text_config": {"num_attention_heads": 8, "head_dim": 256, "max_position_embeddings": 131072}}', 8600000000, 0.53, 24576)
    check(wide[0] in (512, 1024, 2048) and 8 * 4 * wide[0] * (wide[1] if wide[1] > 0 else 131072) < 3 * 1024 * 1024 * 1024, "heads of 256 build the table too (Qwen3.5 asked for 64 GB; D-12671)")
    var q35 = prefill_limits('{"text_config": {"num_attention_heads": 8, "head_dim": 256, "hidden_size": 1024, "max_position_embeddings": 262144}}', 1746942600, 0.41, 24576)
    check(q35[0] > 0, "Qwen3.5-0.8B gets a limit")
    var unsaid = prefill_limits('{"num_attention_heads": 16, "max_position_embeddings": 32768}', 988097824, 0.35, 24576)
    check(unsaid[0] == 0 and unsaid[1] == 0, "a config that doesn't give the head's size keeps MAX's own step")
    var tiny = prefill_limits('{"num_attention_heads": 9, "hidden_size": 576, "max_position_embeddings": 2048}', 269060552, 0.35, 24576)
    check(tiny[0] == 0 and tiny[1] == 0, "a short context fits as it is")
    for bad in ["", "not json", "{}", '{"num_attention_heads": 0, "hidden_size": 64, "max_position_embeddings": 1024}']:
        var b = prefill_limits(String(bad), 1000, 0.35, 24576)
        check(b[0] == 0 and b[1] == 0, "nothing to say about: " + String(bad))
    # unset: every GPU, numbered as nvidia-smi does
    check(indices(visible_gpus(all, "", False)) == "0>0 1>1 2>2 ", "unset")
    # a list of indices, in CUDA's order, renumbered from 0
    check(indices(visible_gpus(all, "1", True)) == "1>0 ", "CUDA_VISIBLE_DEVICES=1: " + indices(visible_gpus(all, "1", True)))
    check(indices(visible_gpus(all, "2,0", True)) == "2>0 0>1 ", "2,0: " + indices(visible_gpus(all, "2,0", True)))
    check(indices(visible_gpus(all, " 1 , 2 ", True)) == "1>0 2>1 ", "spaces")
    # UUIDs, whole or a unique prefix, with or without GPU-
    check(indices(visible_gpus(all, "GPU-2b0cad02-4be1-3933-8210-861d920e6f28", True)) == "1>0 ", "a whole UUID")
    check(indices(visible_gpus(all, "GPU-77aa,GPU-9507", True)) == "2>0 0>1 ", "UUID prefixes")
    check(indices(visible_gpus(all, "2b0cad02", True)) == "1>0 ", "a UUID without GPU-")
    check(indices(visible_gpus(all, "GPU-", True)) == "", "an ambiguous UUID prefix names no GPU")
    # none visible
    for none in ["", "-1", "NoDevBackend", "7", "none", ","]:
        check(len(visible_gpus(all, String(none), True)) == 0, "`" + String(none) + "` must leave no GPU")
    # CUDA stops at the first entry that names no GPU, and a repeat
    check(indices(visible_gpus(all, "1,-1,0", True)) == "1>0 ", "stops at -1")
    check(indices(visible_gpus(all, "0,0,1", True)) == "0>0 ", "stops at a repeat")
    # the choice: physical GPU picked among the visible ones, its visible number on the command line
    var sup = Supervisor("/tmp/g-test-home", "max", 0)
    var m = ModelRef("tiny", "openai-community/gpt2", "", "", "", 0)
    var vis = visible_gpus(all, "1", True)
    var g = sup.pick_gpu(vis)
    check(g == 1 and device_of(vis, g) == 0, "CUDA_VISIBLE_DEVICES=1 picks physical 1 as device 0: " + String(g))
    check(devices_arg(sup.command(m, 9000, device_of(vis, g), 24576)) == "gpu:0", "--devices under CUDA_VISIBLE_DEVICES=1")
    var unset = visible_gpus(all, "", False)
    var u = sup.pick_gpu(unset)
    check(u == 2 and device_of(unset, u) == 2, "unset picks the roomiest physical GPU as itself: " + String(u))
    check(devices_arg(sup.command(m, 9000, device_of(unset, u), 24576)) == "gpu:2", "--devices unset")
    # the limits reach max serve's command line, on a GPU only
    makedirs("/tmp/g108-small-heads", exist_ok=True)
    with open("/tmp/g108-small-heads/config.json", "w") as f:
        f.write('{"num_attention_heads": 32, "hidden_size": 2048, "max_position_embeddings": 131072}')
    # where it goes: on its card alone, so it is card 0 there; the UUID and `gpu:0` go together
    var place = one_card(unset, u)
    check(place[0] == 0 and place[1] == "GPU-77aa0000-0000-0000-0000-000000000002", "the third card: seen alone, as card 0")
    var inner = one_card(vis, g)
    check(inner[0] == 0 and inner[1] == "GPU-2b0cad02-4be1-3933-8210-861d920e6f28", "under CUDA_VISIBLE_DEVICES=1")
    var nameless = parse_smi("0, [N/A], Some card, 60, 24576, 0\n1, [N/A], Some card, 60, 24576, 0\n")
    check(one_card(nameless, 1)[0] == 1 and one_card(nameless, 1)[1] == "", "a card without a UUID keeps its number")
    check(one_card(visible_gpus(all, "-1", True), -1)[0] == -1, "no card")
    # a batch limit for models that write; embeddings keep MAX's own
    makedirs("/tmp/g108-embeds", exist_ok=True)
    with open("/tmp/g108-embeds/config.json", "w") as f:
        f.write('{"architectures": ["Qwen3ForCausalLM"], "num_attention_heads": 16, "hidden_size": 2048, "max_position_embeddings": 32768}')
    check(not writes(ModelRef("e", "Qwen/Qwen3-Embedding-0.6B", "", "/tmp/g108-embeds", "", 0)) and writes(ModelRef("q", "Qwen/Qwen3-0.6B", "", "/tmp/g108-embeds", "", 0)), "what writes")
    check(value_of(sup.command(ModelRef("e", "Qwen/Qwen3-Embedding-0.6B", "", "/tmp/g108-embeds", "", 0), 9000, 0, 24576), "--max-batch-size") == "none", "embeddings keep MAX's batch")
    # where the other engine measures, it also picks how many chats at once: a number of ours could be one it refuses (D-12668)
    var words = ModelRef("q", "Qwen/Qwen3-0.6B", "", "/tmp/g108-weights", "", 0)
    makedirs("/tmp/g108-weights", exist_ok=True)
    with open("/tmp/g108-weights/config.json", "w") as f:
        f.write('{"architectures": ["Qwen3ForCausalLM"]}')
    with open("/tmp/g108-weights/model.safetensors", "w") as f:
        f.write("not a header, only a size")
    var roomy = sup.command(words, 9000, 0, 24576, 24000)
    check(value_of(roomy, "--max-batch-size") == "32" and "--legacy" not in roomy, "room enough: 32 at once")
    var full = sup.command(words, 9000, 0, 24576, 4000)
    check(value_of(full, "--max-batch-size") == "none" and "--legacy" in full, "a full card: the engine that measures, and its own number")
    for arch in ["Qwen2_5_VLForConditionalGeneration", "Qwen3VLForConditionalGeneration"]:
        with open("/tmp/g108-weights/config.json", "w") as f:
            f.write('{"architectures": ["' + arch + '"]}')
        check(value_of(sup.command(words, 9000, 0, 24576, 24000), "--max-batch-size") == "none", "a model that sees: MAX's number")
    for arch in ["Qwen3_5ForConditionalGeneration", "Gemma4ForConditionalGeneration", "Qwen3VLMoeForConditionalGeneration", "Lfm2VlForConditionalGeneration", "KimiK25ForConditionalGeneration"]:  # (MAX serves these with the other engine; D-12670)
        with open("/tmp/g108-weights/config.json", "w") as f:
            f.write('{"architectures": ["' + arch + '"]}')
        check(value_of(sup.command(words, 9000, 0, 24576, 24000), "--max-batch-size") == "32", arch + ": 32 at once")
    # a reading is kept for 5 s, and taken again when a model came or went
    _ = sup.gpus()
    check(sup.gpu_at != 0, "kept")
    sup.read_again()
    check(sup.gpu_at == 0 and sup.apps_at == 0, "asked again")
    # embeddings kept in 32 bits are served in 32 (MAX's own choice, 16, fails on them); a model in 16 is left alone
    for k in range(2):
        var head = String('{"__metadata__":{},"a":{"dtype":"') + ("F32" if k == 0 else "BF16") + '","shape":[1]},"ids":{"dtype":"I64"}}'
        with open("/tmp/g108-embeds/model.safetensors", "w") as f:
            f.write(chr(head.byte_length()) + "\0\0\0\0\0\0\0" + head)
        var e = sup.command(ModelRef("e", "Qwen/Qwen3-Embedding-0.6B", "", "/tmp/g108-embeds", "", 0), 9000, 0, 24576)
        check(safetensors_total("/tmp/g108-embeds") == 2, "the notebook counts the weights")
        check(value_of(e, "--quantization-encoding") == ("float32" if k == 0 else "none"), "32-bit embeddings on a card " + String(k))
    for stub in ["", "abc"]:
        with open("/tmp/g108-embeds/model.safetensors", "w") as f:
            f.write(String(stub))
        check(safetensors_total("/tmp/g108-embeds") == -1 and not stored_in_32("/tmp/g108-embeds"), "a file without a header is not read")
    # Restart on a 16 GB Mac: 10 GB that are going count as free, and no more than that
    var gb = 1024 * 1024 * 1024
    check(mac_too_full(10 * gb, 4096) != "" and mac_too_full(10 * gb, mac_free_after(4096, 16384, 10 * gb)) == "", "Restart on a Mac")
    check(mac_too_full(20 * gb, mac_free_after(8192, 16384, gb)) != "" and mac_free_after(12288, 16384, 10 * gb) == 16384, "a big one is still refused while a small one stops")
    with open("/tmp/g108-embeds/model.safetensors", "w") as f:
        f.write("version https://git-lfs.github.com/spec/v1")  # (no header: its first 8 bytes say 2e18; asking for that much would end the service)
    check(safetensors_total("/tmp/g108-embeds") == -1, "a damaged file is not read")
    check(value_of(sup.command(ModelRef("q", "Qwen/Qwen3-0.6B", "", "/tmp/g108-embeds", "", 0), 9000, 0, 24576), "--quantization-encoding") == "none", "a model that writes keeps MAX's choice")
    var small = ModelRef("small", "acme/small", "", "/tmp/g108-small-heads", "", 0)
    var on_gpu = sup.command(small, 9000, 0, 24576)
    check(value_of(on_gpu, "--max-batch-input-tokens") == "512" and 38912 <= Int(value_of(on_gpu, "--max-length")) < 131072, "the limits on a GPU")
    var on_cpu = sup.command(small, 9000, -1, 0)
    check(value_of(on_cpu, "--max-batch-input-tokens") == "none" and value_of(on_cpu, "--max-length") == "none", "no limits on the processor")
    var none = visible_gpus(all, "-1", True)
    check(sup.pick_gpu(none) == -1 and device_of(none, -1) == -1, "no visible GPU picks none")
    check(devices_arg(sup.command(m, 9000, device_of(none, -1), 0)) == "none", "no visible GPU: no --devices (the CPU path)")
    # a model sees its own card alone, by the name that holds whatever order CUDA counts in
    var env = sup.child_env("GPU-2b0cad02-4be1-3933-8210-861d920e6f28")
    check("CUDA_VISIBLE_DEVICES=GPU-2b0cad02-4be1-3933-8210-861d920e6f28" in env, "the child sees one card")
    check("MAX_SERVE_METRIC_RECORDING_METHOD=NOOP" in env, "no statistics port: two models can run")
    for e in sup.child_env():
        check(not e.startswith("CUDA_VISIBLE_DEVICES"), "no card named: what this program was given stays")
    # the share of a card (measured on a 3090 with MAX 26.8: SmolLM2 1.7B failed at 0.35 and 0.45 with 1.6 GB in use, ran at 0.55)
    check(memory_fraction(3422777952, 24576, 1558) == "0.55", "1.7B: " + memory_fraction(3422777952, 24576, 1558))
    check(memory_fraction(3422777952, 24576, 1300) == memory_fraction(3422777952, 24576, 1600), "a little more in use keeps the share, and so what MAX prepared")
    check(atof(memory_fraction(3422777952, 24576, 5593)) > atof(memory_fraction(3422777952, 24576, 1558)), "what other programs hold counts")
    check(memory_fraction(3422777952, 81920, 0) == "0.35", "a big card: " + memory_fraction(3422777952, 81920, 0))
    check(memory_fraction(40000000000, 24576, 0) == "0.95", "never more than 0.95")
    check(memory_fraction(0, 24576, 0) == "0.35" and memory_fraction(1, 0, 0) == "0.35", "nothing known")
    # MAX's measuring engine when its fixed reserve doesn't fit: a small card, a 7B on 24 GB, a second model; not otherwise
    check(tight(3087467144, 8192, 500) and tight(15231233024, 24576, 1558) and tight(3422777952, 24576, 14000), "tight")
    check(not tight(3422777952, 24576, 1558) and not tight(3087467144, 16384, 500) and not tight(0, 24576, 0), "roomy")
    # how many answers at once: on a card only
    check(value_of(on_gpu, "--max-batch-size") == "32" and value_of(on_cpu, "--max-batch-size") == "none", "answers at once")
    # what a model holds on the card: its own lines and those of the processes it started
    var me = Int(external_call["getpid", Int32]())
    var apps = String(me) + ", 10396\n" + String(me) + ", 256\n1, 5550\nnot, a line\n"
    check(card_gb(apps, me) == 10.4, "its own: " + String(card_gb(apps, me)))
    check(parent_of(me) > 1 and card_gb(apps, parent_of(me)) == 10.4, "a process it started counts as its own")
    check(card_gb(apps, 4194303) == -1 and card_gb("", me) == -1, "not on the card")
    # the port sandbox scrubs credentials, never CUDA_VISIBLE_DEVICES
    check(len(scrub(["CUDA_VISIBLE_DEVICES", "CUDA_DEVICE_ORDER"], False)) == 0, "the sandbox dropped CUDA_VISIBLE_DEVICES")
    print("gpu visible: ok (indices, UUIDs, none, renumbered --devices, kept by the sandbox)")
