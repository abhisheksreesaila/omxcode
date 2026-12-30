# DROID says success. Look closer. (D1, 2026-12-28)

What all 95,658 episodes of `lerobot/droid_1.0.1` show when you ask the demo's question, and what four of them look like.
Data: DROID (Khazatsky et al., 2024), via Hugging Face `lerobot/droid_1.0.1`; credit DROID wherever these pictures are shown.

## The counts (every episode, from `meta/episodes` only)
Read with one pyarrow process from the 8 `meta/episodes` files: 95,658 episodes, 7 columns, **4.5 s** (cold, USB disk).

| Question | Episodes |
|---|---|
| Marked successful (`is_episode_successful`) | 78,864 |
| … whose instruction needs a grip (put, place, take, remove, pick, grab, lift, insert, hang, stack) | 44,975 |
| … and whose gripper range is under 0.05 (barely moved) | 86 |
| … under 0.10 | 172 |
| … under 0.20 | 356 |
| Successes whose gripper reading never changed at all (range exactly 0, any instruction) | 4,908 |
| Successes shorter than one second (under 15 frames; two are a single frame) | 48 |
| Successes with no instruction | 4,182 |

Gripper range = `stats/observation.state.gripper_position/max − min` for the episode. Episode numbers are 1.0.1's, not those of
`jnogga/droid_success` used earlier (so the research's 46 / 78980 / 79206 / 83332 differ here: 83332 is a failure in 1.0.1).

## Four episodes watched (wrist camera, 8 frames across the episode, streamed from the Hub by range: no full download)

| Episode | Instruction | Label | What the video shows | Call |
|---|---|---|---|---|
| 18124 | "Pick up the block" | success | Fingers open the whole time; the block slides in front of the gripper and is never lifted | **bad label**: the task wasn't done |
| 4185 | "Put the pen on the table" | success | The robot opens a cupboard door; no pen | **wrong instruction** |
| 3302 | "Take lid off the bowl" | success | Fingers never close; the lid is slid off | done another way: a "take" with no grasp |
| 11922 | "Put the white lid on the transparent bowl" | success | The lid is pushed with open fingers | unclear: maybe fine as a push |

![18124](../img/droid-look-closer/wrist-18124.jpg)
![4185](../img/droid-look-closer/wrist-4185.jpg)
![3302](../img/droid-look-closer/wrist-3302.jpg)
![11922](../img/droid-look-closer/wrist-11922.jpg)

**So:** the gripper reading tells the truth in all four (the fingers really are open), so these are not sensor faults. A cheap
question over the episode table finds candidates; a person has to look to call them (one in four was fine, one was a different
task). That is the demo: the table narrows 78,864 successes to a few hundred, the eye decides.

## Fetching video on demand works
`ffmpeg -ss <from> -t <len> -i https://huggingface.co/datasets/lerobot/droid_1.0.1/resolve/main/videos/<camera>/chunk-000/file-NNN.mp4`
pulled one episode's 13 s out of a 457 MB file by HTTP range (the Hub answers `accept-ranges: bytes`), decoded by dav1d (AV1).
Times not measured carefully yet (seconds, on a home connection).

## Not done yet
- The other ~80 grip-less "successes" are not watched; the count of bad ones among the 86 is unknown (4 watched: 2 bad, 1 other way, 1 unclear).
- FiftyOne and Hugging Face's dataset visualizer not yet tried on the same question.
- The timed side-by-side (one person, script + viewer vs omxplorer) not filmed.
