# Goal 108: omxconsole, ready to lose "alpha" (30 December 2026)

**Aim:** the wrapper around MAX does its main jobs well (find a model that runs, serve it, share it on the network,
measure it), on current MAX, for people and for agents. Porting is an experiment and says so.

**How far:** ready to ship; every check passes. MAX 26.8 ran on a graphics card on 30 December in the afternoon (both were in
use by another project the night before). Nothing is pushed or published.

| | Result |
|---|---|
| M1 MAX 26.8 starts | PASS: 26.8.0, all 10 flags accepted, 134 designs |
| M2 MAX 26.8 on the GPU | PASS on an RTX 3090: Qwen2.5-0.5B ready in 18 s, Qwen3-0.6B in 14 s (both compiled once before), both answer. The first run failed and found a real fault, below |
| M3 the benchmark is right | PASS: 195 to 196 of 200 tokens a second in all four cases |
| M4 compatible means it runs here | PASS: 21 verdicts, each "no" with its reason |
| M5 an agent, from one link | PASS: 26 commands, 19 steps; Gemini found, pulled and called a model from the page alone. The page was filled in after that run |
| M6 the page tells the truth | PASS |
| M7 Mojo 1.3, on its own branch | PASS: it builds, its tests and M3 to M5 pass, and the attack below is refused. It waits for `omx-e1-engine` to land |

**Review:** Neon, three rounds: needs work (8), needs work (2), PASS; the Mojo 1.3 branch: needs work (4), PASS. A security audit by Opus found one critical hole.

## The security hole
It is in the download people can get today. With "Make it secure" on, someone on the same network, with no key, could switch
the connection to another protocol (`Upgrade: h2c`), get past Caddy, and use the admin routes: make themselves a key, start and
delete models. I ran the attack against a throwaway copy and it worked. It is closed twice, once in Caddy's settings and
once in the server, and each lock was proven alone (`tests/h2c_tunnel.py`). Any other app that puts `mojoui.serve` behind a
proxy needs the same fix. With sharing off, the service answers this computer only.

## What the graphics card found
- **Small models with attention heads of 64** (Qwen2.5-0.5B, and by its shape Llama 3.2 1B, not run) make MAX 26.8 ask for far more
  working memory: 14.3 GB, over the model's share. They now read a prompt in smaller steps (D-10822). Llama 3.2 1B also gets a shorter context.
- **Our own suggested models said "can't tell".** Their design wasn't in our list, and the Hub's answer was dropped. Fixed.
- Reviewed by a fresh Claude (Gemini was signed out): needs work on tests, which are now stronger. Neon then found that bigger heads (256) were slowed too, and one suggestion still unknown: both fixed. Neon's check of those fixes (453eb6d5): PASS, two small notes on the scripts, both applied.

## What changed
- **Finding models:** search and pull use one judge: design, file format, graphics card, memory. It says "untested" when it
  doesn't know.
- **Waiting calls:** 40 calls can wait for a model while other requests answer in 1 ms. The fifth used to be refused.
- **Benchmark:** counts tokens the way 26.8 sends them, about ten at a time, and counts reasoning text.
- **`omxc`:** bench, bench-results, bench-history, share, unshare, network.
- **Sharing:** the app now knows when it is on. It used to say "not shared" while it was.
- **Limits:** 32 calls at once for each key, 16 MB a request.
- **Words:** no "alpha"; porting under Labs; omxpert linked there as separate research.

## Not done
- Sharing over the internet, a chat window, running models on a Mac's graphics chip.
- Qwen3 and Gemma 3 need MAX's add-on package `max-contrib`. The app says so when it is missing.
- For the first minute after a start, search can't say yet what runs (`fit` is null, with a warning).
- NVFP4 files are "untested" on every card here: none of ours can check them.
- Four minor review findings, none reachable from the network (D-10819).

## Found on the way: the other Mojo 1.3 branch
`omx-e1-engine` (as of cd1ff14c) builds, but the framework there loses the first five headers of every request and reply.
Servers get no keys, no cookies and not the header that tells a network caller from a local one; downloads that Hugging
Face sends on to another server fail. Fixed on `omxconsole-mojo-1-3`; that branch needs the same fix before it lands
(`docs/goals/108/mojo-1.3.md`).

## Three decisions to look at
1. D-10815: h2c is off for every app on `mojoui.serve`.
2. D-10802: MAX's graph capture is no longer turned off for every model. Its effect on speed isn't measured.
3. D-10814: Mojo 1.3 stays on its own branch until `omx-e1-engine` lands.

## See it
`scripts/check 108` in this worktree. The page is `docs/omxconsole.html`; the agents' page is `docs/omxconsole-llms.txt`.

**Published 30 December 2026** with the owner's yes: the downloads first, then main and the site. **Next:** Mojo 1.3 after January 4.
