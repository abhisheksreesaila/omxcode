# Goal 106 report: AG-UI at CopilotKit 2.0's level, and past it

**End goal (owner, 2026-12-07):** "AG-UI support in omxcode is good, but needs to be this good or better to be relevant"
(CopilotKit 2.0's candidate release). **Result:** all seven milestones pass; the four gaps against CopilotKit 2.0 are closed
on Linux (GTK) and the web host. Branch `goal-106-agui`, not merged, not pushed.

## The checker (`scripts/check 106`, Colab L4 VM, 2026-12-08)
```
M0: PASS  disk /home 243 GB, build/ 243 GB; 6 AG-UI tests pass
M1: PASS  PriceTag (composed), Gauge (drawn) on GTK and web; schema, validation, preview tested
M2: PASS  1000 components: tools 13853 bytes, validate 1.236 ms, describe then render ok
M3: PASS  44 samples render (checked against upstream); bound text updates and the click's event validates on GTK and web
M4: PASS  threads and transcripts survive a restart on GTK and web
M5: PASS  13 lines of app code; fresh checkout to a card on screen in 185 s
M6: PASS  matrix current, lints clean, old tests pass, comparison written, reviewer PASS
```
M0–M2 and M4–M5 at 7d141240; M3 and M6 re-run after the review's last two should-fixes. The reviewer (Gemini Neon, the
other family) passed it in round 3 after two NEEDS WORK rounds: docs/goals/106-review.md.

## What a developer gets
| | API | Proof |
|---|---|---|
| Your own components | `Catalog().compose(name, about, props, template)`; `kit.add[MyDrawn]()`; `chat.set_catalog(kit^)` | tests/test_genui_custom.mojo, examples/agentcustom ([m1-gtk.png](106/m1-gtk.png)) |
| Catalogs of any size | automatic past 48 KB: names only + `describe_components`, answered in the app | 1,000 components: 13,853 B of tools (full: 618,371), validate 1.24 ms; tests/test_genui_big.mojo |
| A2UI v1.0 | `mojoui.a2ui`; surfaces arrive over AG-UI activity events as CopilotKit 2.0 sends them | 44 official samples; [before](106/m3-gtk.png) / [after a data update](106/m3-gtk-after.png); the click validates against the official schema |
| Threads that last | `chat.keep_threads("myapp")` | restart on GTK and web, same transcript and screens ([m4-web.png](106/m4-web.png)) |
| Five-minute start | docs/quickstart.md, `AgentApp[chat, theme]` | examples/agentstart (13 lines): fresh checkout to a card in ~185 s (171 s of it the first Mojo build) |

The honest comparison table is in docs/agui.md, "Against CopilotKit 2.0".

## 30-second demo (after `pixi install`)
```bash
pixi run python scripts/agui_agent.py --serve --scenario start &   # the scripted agent on :8765
scripts/build.sh agentstart linux && build/agentstart/linux/agentstart
```
Or follow docs/quickstart.md. A2UI: `--scenario a2ui` with `examples/agenta2ui`; your own components: `--scenario custom` with
`examples/agentcustom`.

## Three decisions worth a second look
1. **D-10610: the GTK host's segmented control looks up `adw_toggle_*` at run time** (falls back to linked toggle buttons on
   libadwaita < 1.7). It made the VM build possible, and the reviewer checked the ABI, but **it has never run on libadwaita ≥ 1.7,
   your Arch machine**. Build one GTK example here once the GPU gate is free.
2. **D-10628: A2UI clicks go back in CopilotKit's envelope** (a field named `copilotkit` in forwardedProps), opt-in. It means
   CopilotKit-built agents work unchanged; the cost is their name on our wire. A neutral default is a small change if you prefer.
3. **D-10618/D-10622: past 48 KB the agent sees only component names** (plain text, not an enum) and asks for details. It beats
   CopilotKit on size; no real model has yet been measured choosing well from 994 bare names.

## Not done / unverified
Mac, iPhone, Android not run; no real model or real CopilotKit runtime in the loop; MCP Apps parked (D-10602); A2UI `@checks`,
media, inline catalogs unsupported; the GTK Divider in A2UI cards stops short of full width; goal 48's speed numbers are
against CopilotKit 1.84.1, not 2.0.

**Next:** prove the GTK path on libadwaita ≥ 1.7 here, then race CopilotKit 2.0 itself.
