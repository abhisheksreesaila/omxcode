# omxplorer for robotics, round 2: "DROID says success. Look closer."

Status: draft (building on the owner's go-ahead of 12-28, quoted below; the owner approves or cuts this text)
<!-- Owner 2026-12-28, in their words: "it has to make a robotics engineer download ... the import should be instantaneous ...
public link where I just say, hey, import ... Open in Colab and use it ... absolute zero friction ... pick one pain point and then
show it that this is the only app that makes it possible ... The best videos are the ones where you do it with another app and you
show why it takes less time." The pain was picked from docs/research/robotics-pain-points-2026-12.md, as the owner asked. -->

## Why
- **In one sentence:** a robot-learning engineer with thousands of demos can't watch them all and can't trust the scores; omxplorer
  opens all 95,658 DROID episodes from a link in seconds, and lets them ask, watch, mark and export a keep list in one window.
- **The pain, in a user's words:** "once a dataset grows past a few dozen episodes, reviewing each one … is impractical. Bad episodes
  … stay in the training set simply because nobody had time to find them." Goal: "watch 200 episodes" → "watch these 8"
  (LeRobot issue 3760). Filtering bad demos lifted success 15–35 % (Demo-SCORE); one DROID fine-tune is 384 H100-hours.
- **Why us:** the steps exist as separate tools (script → episode number → viewer → back). Nobody joins them on the person's own
  machine, offline, free. A person must look (scores mislead, two papers 2026-06); an app beats a script at that.

## Who
- **First:** a robot-learning grad student or startup ML engineer training on LeRobot / DROID / Open X data, on a Linux box with an
  NVIDIA GPU or a Mac.
- **The moment:** before a fine-tune, "which of these demos are junk?"
- **Today:** a pyarrow script that prints episode numbers, `lerobot-dataset-viz` one episode at a time, `lerobot-edit-dataset`.

## What it does
1. **Opens a LeRobot dataset where it lies, tables first.** `omxplorer /path/to/dataset` or Open… on a LeRobot v3 folder: one row per
   episode (task, success, length, gripper range, building, date …) straight from `meta/episodes`, in about a second for DROID.
   The frames come when asked (a question that needs them, a row being watched). Video only for the episode being watched.
2. **Opens one from a link.** `omxplorer hf://lerobot/droid_1.0.1` (or the dataset's huggingface.co URL, or an "Open in omxplorer"
   button on a web page): only what the first screen needs is fetched; no 1.8 TB download. Frames and clips come on demand and are
   kept in the Hugging Face cache, so the next open is local.
3. **Ask, watch, mark, export.** The fleet questions, the video at a row's moment, marking rows good or bad, a rule you can read,
   and the keep list out as Parquet/CSV (R2's exit ramps), all as round 1 made them for bags.

**The demo:** "95,658 robot demos. Some are bad. Which?" Successes whose instruction says put / take / remove but whose gripper never
closed; watch, mark ~12, export, beside a script + viewer doing the same, both clocks running. Claim *episodes checked by eye per
minute*, never "10× faster queries" (one pyarrow thread scans 2,803 episodes in 0.41 s; the research checked).

**Not in this version:** Colab (its proxy has no websockets; half a day after the release, kept only if our HTTP fallback works there),
models over frames (YOLO, SAM, CLIP: Foxglove, FiftyOne and others already do it; the engine has the embed pipeline when it earns a
place), training, deleting episodes from a dataset, private or gated repos beyond HF_TOKEN.

## How we'll know it worked
- **Done means:** on a clean Linux machine with the released download, `omxplorer hf://lerobot/droid_1.0.1` shows 95,658 episode rows in
  under 10 s on a home connection; the demo question answers over all of them; tapping a row plays that episode's camera at the moment;
  the keep list exports. The same from a local folder in about a second. Mac the same where it builds.
- **It's working when:** someone outside posts or files an issue about their own LeRobot data opened in omxplorer.

## Decisions and trade-offs
- **One pain, not three.** Pro: a demo anyone can check (public data, episode numbers). Con: field-robot triage (pain 1) waits;
  bags still open as round 1 left them.
- **Tables first, video on demand.** Pro: "instant" is real at 95k episodes. Con: the first watch of an episode waits for its clip.
- **Hugging Face as the link.** Pro: where the datasets already are; no server of ours. Con: a dataset elsewhere (S3, a lab NAS)
  needs a path or a plain https URL.
- **Free, offline, no account, MIT.** The research: "Foxglove requires an annoying account"; teams work offline.

## Risks
- **The suspicious episodes may be sensor faults, not bad demos.** Then the story is "find broken recordings", which still works. We
  watch them before filming.
- **"The only app" may be false.** FiftyOne and Hugging Face's own viewer come closest; try both on DROID before saying it.
- **Release in four days.** If the link open isn't solid by 01-01, the release opens local folders and the film says so.
