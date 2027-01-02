# Goal 108: omxconsole, ready to lose "alpha"

**North star (owner, 2026-12-30):** "why do we say it's alpha, it should be prime time… upgrade to latest Mojo and MAX…
download compatible models, help deploy local LAN/WAN via Caddy, benchmark; porting is experimental… it should support
UI and agent behaviour and tell readers how to enable agents to use it, by giving me llms.txt." Their answers: share with
a team and agents first; MAX only; upgrade before January 4. Then: "go on autopilot, I am sleeping now."

Branch `omxconsole-1-0`, worktree /mnt/data/worktrees/omxconsole-1-0, from a05edb8c. This run is the part before the
January 3 freeze (A to D of the brief). It ends at ready to ship.

| # | Milestone | Proof (`scripts/check 108 [Mn]`) |
|---|---|---|
| M1 | MAX 26.8 starts from consoled | every flag consoled passes is accepted by 26.8's own parser; the architecture list comes from 26.8 with the Qwen3 and Gemma 3 add-on; a missing add-on is said in words |
| M2 | MAX 26.8 serves | on the GPU: a pulled Qwen2.5-0.5B and a Qwen3-0.6B each load and answer through consoled; the log names the engine |
| M3 | The benchmark is right on 26.8 | a fake server sending 10 tokens a chunk, and one sending reasoning text, both give the true tokens per second within 5 % |
| M4 | Compatible means it runs here | search and pull judge design, file format, GPU generation and memory, each "no" with its reason; no model is called supported unless that was checked; 10 real Hub models judged and compared with a table written by hand from MAX's source |
| M5 | An agent can use it from one link | `docs/omxconsole-llms.txt`; every command and route in it exists; an agent from another model family, given only that file and a running daemon, finds, pulls and calls a model |
| M6 | The page tells the truth | no "alpha"; what is tested and what isn't, in plain words; porting and omxpert under Labs |
| M7 | Mojo 1.3 | on its own branch: consoled and the console build and their tests pass, or the exact blocker is recorded. Stop-if: anything red on January 2 at 18:00 waits |
| M8 | Plain reasons | a model that cannot start gives its reason, and a guessed token count gives no speed (added 1 January 2027, after the review; fails on the 1.0 download) |
| M9 | Quitting frees the memory | a stopped daemon takes its models with it, also with 256 open files allowed (a Mac) and when a model ignores SIGTERM (added 1 January 2027: the first 1 January Mac build left MAX running) |
| M10 | A model that dies says why | MAX crashing while a chat waits: the chat is answered within 15 s with the line of the log that says why (added 2 January 2027: on an NVIDIA T4 it waited 10 minutes) |

**Judged (by Neon, from the output alone):** 1. Does each refused model say why in words a non-specialist follows?
2. Could an agent start from llms.txt with no other page? 3. Does the page claim anything the checks don't show?
4. Is anything experimental presented as finished?

**Out of bounds:** pushing, publishing the page or the download, touching the owner's daemon (:11435) or ~/.mxc,
stopping anyone else's job, sustained GPU load, spending Colab credit, internet sharing (needs its security audit).

**Machine:** GPU work only when `scripts/gpu-free` says yes, short and one model at a time. Builds take the machine lock.

**Assumptions:** decisions D-10801 on, in docs/decisions.md. **Budget:** 80 turns.
