# What hurts most about recorded robot data, in robotics people's own words (2026-12-28)

For: picking ONE pain to demo in the 2027-01-01 omxplorer release.

## The answer
- **Most common pain:** something went wrong, and someone digs through bags by hand to find the moment.
- **Best pain to demo:** *"I have thousands of robot demos. Some are bad. I can't watch them all, and the scores can't be trusted."*
  It is the same act (find the bad ones, look, decide), but the data is public, the cost is measured, and we found no tool
  that closes the loop at that scale. Foxglove and Roboto shipped search across bags in summer 2026.
- **Do not say "10x faster than Python".** We checked: one thread of plain pyarrow scans 2,803 DROID episodes in 0.41 s.
  The slow part is the person: script → episode number → viewer → back to script → delete list. Demo that.
- **Blocker:** the app doesn't open a raw LeRobot folder yet. Today the data goes through `scripts/robot_data.py`.

## How to read the evidence
Each quote is tagged. **[user]** has the problem. **[builder]** made a free tool for their own problem. **[vendor]** sells the
fix, so treat its numbers as marketing. **[paper]** is a paper's abstract. Most public talk is by builders and vendors; plain users are few.

Not covered: Reddit blocks direct reading, so posts came from a public archive that later cut us off. r/ROS and part of
r/robotics were read. r/SelfDrivingCars, r/MachineLearning, r/computervision and r/LocalLLaMA were **not**. Ranking is my
judgement from about 300 posts, issues and pages skimmed, not a survey count.

---

## Top 5 pains

### 1. Finding the moment it went wrong, across many bags
**Who:** robot startups with robots in the field, field engineers, AV data teams. **How often:** the most repeated complaint.
**Cost:** hours per incident, by senior people.

- [vendor, but speaking of 7 years consulting for 50+ clients] "try rummaging through multiple mcap files by hand to see where
  a fault happened". Asked if finding or interpreting takes longer: "it's definitely the data triage."
  msadowski (Foxglove), Hacker News, 2025-10-03: https://news.ycombinator.com/item?id=45461717 and https://news.ycombinator.com/item?id=45466388
- [builder] "scrubbing bags manually to find where things went wrong sucks so i built this."
  r/ROS, 2026-07-09: https://reddit.com/r/ROS/comments/1us4ppy/built_a_tool_that_autoflags_failures_in_rosbags/
- [user] An agent checks every new mcap, but it's "still not as good as visualizing and combing through the data manually, but
  probably more scalable". r/ROS, 2026-07-03: https://reddit.com/r/ROS/comments/1ummnj0/what_would_actually_be_useful_in_a_tool_that_lets/ovgk05k/
- [vendor] "grep through 500GB of logs, and 5 hours later you're still guessing".
  Ferronyx, r/ROS, 2026-01-03: https://reddit.com/r/ROS/comments/1q2sqvb/we_built_ferronyx_because_ros_debugging_in/

**Used today:** Foxglove or RViz on one bag at a time, PlotJuggler, throwaway Python, `grepros`. "10 minutes or more just to
retrieve the right dataset before even beginning analysis" ([vendor] Slip Robotics story, undated: https://www.foxglove.dev/customers/slip-robotics).
**AV version:** "engineers watch entire drive logs and surface qualifying events. Not only does this method fail to scale as
fleets grow…" ([vendor] Applied Intuition: https://www.appliedintuition.com/blog/ai-for-mining-massive-autonomy-datasets). Wayve
calls it "searching for a needle not just among one haystack, but many haystacks" (QCon talk: https://www.infoq.com/presentations/autonomous-driving-data).
**Why not our demo:** it is crowded. Foxglove announced search over all recordings, including `visual("stairs") AND …`, on
2026-08-18 (https://discourse.openrobotics.org/t/foxglove-has-agents-now/57496). Roboto Agents "automatically reviews every new bag"
(2026-08-17: https://discourse.openrobotics.org/t/roboto-agents-agentic-triage-root-cause-analysis-and-data-curation-for-rosbags-and-mcap/57438).
Both are cloud products; Foxglove staff confirm the images are analysed after upload. I also found no big public fleet of failing bags.

### 2. Bad episodes hiding in training data
**Who:** robot-learning grad students, startup ML engineers, anyone training on LeRobot, DROID or Open X. **How often:** the fastest-growing
topic of 2026; at least five free scoring tools appeared. **Cost:** wasted GPU runs and robot time. One full DROID fine-tune is "approximately 2 days on 8x H100 GPUs"
(384 GPU-hours: https://github.com/Physical-Intelligence/openpi/blob/main/examples/droid/README_train.md).

- [user/builder] "once a dataset grows past a few dozen episodes, reviewing each one in `lerobot-dataset-viz` is impractical. Bad
  episodes… stay in the training set simply because nobody had time to find them." Goal: turn "watch 200 episodes" into "watch
  these 8". A second person, 2026-11-26: "it matches exactly the pain point we hit".
  LeRobot issue 3760, 2026-06-10: https://github.com/huggingface/lerobot/issues/3760
- [user] "we have found data filtering to significantly improve policy performance." Physical Intelligence, on DROID (link above).
- [paper] "sifting through demonstration datasets is time-consuming and costly". Filtering gave "15-35% higher absolute success
  rate". Demo-SCORE (Stanford), 2025-03-05: https://arxiv.org/abs/2503.03707
- [user] Removing bad episodes, "about 20–40% in our case", "led to clearly better learning". One person's blog, undated:
  https://dev.to/ankk98/teleoperation-data-quality-for-imitation-learning-what-actually-breaks-the-model-1abc

**Used today:** a script or scoring CLI gives numbers, a viewer shows one episode, `lerobot-edit-dataset` deletes by number.
**Why it hurts:** the steps don't connect, and scores alone mislead. Wrong actions at a key moment "are invisible to every
action-only metric we test, and two of them are inverted": bad demos scored better than good ones ([paper] 2026-06-04:
https://arxiv.org/abs/2606.05588). The best defect detector made the *worst* policy, 13.3% success (https://arxiv.org/abs/2606.10229;
same author, simulation, preprints). Voxel51 [vendor, sells here] lists "score, see, decide" as "Unclaimed. Nearly empty",
2026-08-13: https://voxel51.com/blog/robot-data-quality-scoring

### 3. Getting data out: bag → table → training set
**Who:** everyone who trains or analyses; worst for small teams. **How often:** very common. **Cost:** days of glue code, redone when
topics or formats change. No measured hours found.

- [builder] "1. Record terabytes of bag data. 2. Want to analyze it later. 3. Write a throwaway Python script. 4. Repeat from
  step 3 forever." r/robotics, 2026-04-29: https://reddit.com/r/robotics/comments/1sz4w05/built_an_opensource_tool_to_make_rosbag_analysis/
- [user] A ROS 2 lab wanting to train "has to pick between incompatible community bridges or write their own." Six such projects
  exist. LeRobot issue 4368, 2026-08-07 (+8, 27 comments): https://github.com/huggingface/lerobot/issues/4368
- [vendor] The script "inevitably becomes 800+ lines of fragile Python". Traceplane, undated: https://traceplane.pages.dev/blog/convert-rosbag2-to-lerobot-format

**Why not our demo:** each lab maps topics to actions its own way, so a demo on our bag doesn't prove it works on theirs.

### 4. Silent damage: clocks that drift, dropped frames, dead topics
**Who:** multi-sensor labs, robot-learning teams, AV perception. **How often:** moderate. **Cost:** high, because it is found after training.

- [builder] "Cameras would be on one clock, joint states on another… you just get a policy that learned a world 30 ms out of phase."
  r/ROS, 2026-09-01: https://reddit.com/r/ROS/comments/1w44ue4/i_kept_finding_robot_datasets_with_skewed_clocks/
- [vendor] "frozen cameras, missing topics, timestamp drift, and duplicate recordings can quietly enter training data." Hebbian
  Robotics (YC), 2026-08-31: https://news.ycombinator.com/item?id=49510632
- [builder] All 10 public LeRobot datasets audited had made-up timestamps (frame ÷ fps), so "Dropped frames are invisible."
  2026-11-17: https://discuss.huggingface.co/t/report-cards-02-ten-public-lerobot-datasets-audited-every-timestamp-is-a-grid/191969

**Why not our demo:** public LeRobot sets can't show it (see the last point). We should still flag it on bags.

### 5. Getting logs off the robot and keeping them
**Who:** field teams, student teams. **How often:** common. **Cost:** lost evidence and repeat visits.

- [user] `find /var/log/bagfiles -type d -mtime +14 | xargs rm -rf`, "Otherwise we fill the SSD hard drive on our production
  field units." ROS Discourse, 2020-07-30: https://discourse.openrobotics.org/t/rosbag-inspection-survey/15513
- [user survey, 88 answers, AWS, 2020] most "delete rosbags within a week or never delete until they run out of diskspace" (same thread).
- [user] A 30-person race-car team: "We went through a period of using USB sticks". 2023-11-20. The next post, eight months later:
  "did you find something to manage all the data?" https://discourse.openrobotics.org/t/rosbag-data-management-for-robotics-projects/34745

**Why not our demo:** it's upload agents and storage. That is not what we do.

---

## What people run over logs today (classic ML, not LLMs)
- **Common pieces:** YOLO boxes, CLIP/SigLIP search, SAM masks, small success classifiers, plain rules (idle, jerk, gripper).
  Roboto's ROSCon 2023 slides show YOLOv8 as a cloud job on each new bag (https://roscon.ros.org/2023/talks/Surviving_the_Flood_of_Rosbags.pdf).
- **Usually one frame per episode.** Voxel51's MCAP recipe is "Decode one representative frame per episode", then CLIP and a map
  (https://voxel51.com/blog/mcap-robot-log-audit-fiftyone).
- **Time in Python:** trajectory scores are cheap (300 demos in 10 s, against 300 to 360 minutes for methods that train a policy;
  Voxel51 quoting arXiv 2605.01544). I found **no** trustworthy YOLO or CLIP timing over bags. Measure our own.
- **Inside a viewer?** Yes, already: Foxglove (cloud), FiftyOne (plugins), RosBag Resurrector (free, CLIP search,
  https://pypi.org/project/rosbag-resurrector/). "The only app that runs models on logs" would be false.

---

## The pick: "DROID says success. Look closer."

**Why this one**
1. The user pain is stated in one line: "watch 200 episodes" → "watch these 8".
2. The dataset is famous, free and open. Anyone can check our finding.
3. It uses what we have: fleet questions, video on the same cursor, learning a rule from ~20 labels, export.
4. The research says a person must look, which is what an app adds over a script.

**What we checked on real DROID** (3 of ~140 table files, 2,803 episodes, 15 hours; not a random sample)

| Question | Found |
|---|---|
| Marked success, but the gripper hardly moved (<10% of range) | 147 of 2,322 (6.3%) |
| …and the instruction says pick / put / move / remove | 22 |
| …and it reads like a real contradiction (my reading of the text only) | about 4 |
| Marked success, idle more than 40% of the time (openpi's idle rule) | 6 |

- **The simple rule is wrong most of the time, and that is the story.** Most of the 22 are good pushes: "Move the towel to the left".
  The suspicious ones say "Put the big lid on the big pot" (episode 83332), "Take the lid off the flask and place the lid on the
  counter top" (79206), "Remove the lid from the bottle and put it on the couch" (46), "Take the green pepper out of the weaved
  bowl" (78980), with a gripper that never closes. **Videos not watched yet:** it could be a broken gripper sensor. Watch them first.
- **Drop the ">40% idle" question** in `omxplorer-vs-foxglove-rerun.md`. It finds almost nothing.

### 60-second script (split screen, both clocks running)

| Time | omxplorer | The other way (fair, real tools) |
|---|---|---|
| 0–6 s | Caption: "95,658 robot demos. Some are bad. Which?" Open the folder. | Same folder, a terminal. |
| 6–15 s | Ask: "successes that say put or take, where the gripper never closed". Rows appear. | A 15-line pyarrow script. **It is fast too: say so.** It prints episode numbers. |
| 15–28 s | Tap a row: video and gripper line at that moment. A towel being pushed: fine. Next. A lid that needs a grip: not fine. | Copy a number, open it in the LeRobot viewer, find the time, go back, next number. |
| 28–42 s | Mark ~12 rows good or bad. It writes a rule you can read. The list shrinks. | Edit the script by hand, run it again, open the viewer again. |
| 42–52 s | Check the rest quickly. Nothing is deleted: rows are only marked. | A text file of numbers. |
| 52–60 s | Export the keep list for training. Final frame: both clocks, episodes checked on each side. | Still on episode 3 or so (**film it for real; don't script it**). |

**The number to claim:** *episodes checked by eye per minute*, us against script + viewer, timed with one real person. Not query speed.

**Safe line:** "Ask, watch, decide, export: 95,000 demos, one window, on your own machine, free."
**Not safe until checked:** "the only app". FiftyOne is closest: free, opens LeRobot and MCAP, can tag and query episodes
(https://docs.voxel51.com/user_guide/multimodal.html); its indexed MCAP search is in the paid product. Hugging Face's viewer also flags
"low movement, jerky motion, outlier length" and exports a delete command (https://github.com/huggingface/lerobot-dataset-visualizer).
**Try both on DROID before release.** Rerun launched a robotics database on 2026-12-16 (https://news.ycombinator.com/item?id=50921246); not tested.
**Never claim:** that our cleaned set trains a better policy (we haven't trained one), or that gripper rules detect failure across labs
(our own goal 47 report says they don't).

### Dataset
| | Size | Licence | Use |
|---|---|---|---|
| **`lerobot/droid_1.0.1`** https://huggingface.co/datasets/lerobot/droid_1.0.1 | 414.7 GB; **tables only 14.4 GB**; 95,658 episodes; 320×180 AV1 | card says Apache-2.0, DROID paper says CC-BY 4.0: credit DROID either way | the demo: all tables, plus only the video files we show |
| `jnogga/droid_success` + `jnogga/droid_failure` https://huggingface.co/datasets/jnogga/droid_success | 1,143 + 277 GB; 67,029 episodes; H.264 | CC-BY 4.0 | sharper video; the set goal 47 used (31 GB already on disk). Episode numbers differ |
| `lerobot/droid_100` https://huggingface.co/datasets/lerobot/droid_100 | 0.46 GB; 100 episodes | card says MIT | quick "does it open" test; has no success label, so not the story |
| `Voxel51/ABC-130k` subset https://huggingface.co/datasets/Voxel51/ABC-130k | 3.5 GB; MCAP | Apache-2.0 | the same idea on bags, later |

The usual DROID download is "1.8TB of disk storage" (openpi). "Start from 14 GB of tables" is itself a friendly first step.

### To do before filming, in order
1. Watch the suspicious episodes. If they are sensor faults, the story becomes "find broken recordings", which still works.
2. Open a raw LeRobot v3 folder, tables first, video on demand. **If it isn't ready by 01-01, film on the converted fleet and say so.**
3. Run the question over all 95,658 episodes and publish the true counts.
4. Time one person on both sides for 5 minutes each.

---

## What "zero friction" means to these people
- **No ROS install, no account, no upload.** Three free browser bag viewers posted to r/ROS in May and June 2026 lead with this.
  On the big two: "Foxglove requires an annoying account and other licensing crap" ([user] r/ROS, 2026-05-30:
  https://reddit.com/r/ROS/comments/1tqvea7/opensource_browserbased_viewer_for_mcap_ros_bags/ootzxc4/).
- **Must work offline.** "My team routinely has to operate without internet connection while looking at local data" ([user], a paying
  Foxglove customer, 2024-03-12: https://discourse.openrobotics.org/t/foxglove-2-0-integrated-ui-new-pricing-and-open-source-changes/36583).
- **Must be free past 3 people.** Foxglove's free plan is 3 users and 10 GB (https://foxglove.dev/pricing, read 2026-12-28).
- **Their own data, first minute.** The first comments on a new viewer ask about custom messages and why a topic is blank.
  Name whatever we can't read (R1 does this).
- **They dislike pitches.** Replies to one launch: "yet another ad for a saas". To another, the top reply asked for a filter for "AI-
  wrapper spam posts". Post the finding (episode numbers anyone can check), then the tool.
- **They'd rather build it.** "we'll just build it ourself" is how one commenter describes robotics teams
  (https://news.ycombinator.com/item?id=49512337). So: open source, plain Parquet out, works beside their scripts.

**Smallest first run (suggested)**
1. One command that downloads the app and a sample of about 300 MB (the suspicious episodes, good ones beside them, tables and clips, DROID credited), opened on the question.
2. `omxplorer /path/to/your/data` for their own folder (works for bags today).
3. A web copy of the same sample, for people who won't install yet.

**Colab: a useful extra, not the front door.**
- For: robot-learning people already live in notebooks, and it lends a GPU to laptop owners. LeRobot ships Colab notebooks.
- Against: Colab's port proxy doesn't carry websockets. Colab staff: "a known limitation, we're unlikely to be able to address it soon"
  (2022-01-13, issue still open: https://github.com/googlecolab/colabtools/issues/2529). Our web host streams over a websocket; it has an HTTP
  fallback, **never tried in Colab**. A tunnel works but puts the session on a public address. Rerun has an open Colab bug too
  (https://github.com/rerun-io/rerun/issues/9863). GPU sessions also get cut off.
- Nobody was found asking for a Colab demo of a log tool. Give it half a day after the release; keep it only if the fallback works.

## Not verified
- The videos of the suspicious episodes, and any count for all of DROID (only 2.9% of episodes were checked).
- FiftyOne, Hugging Face's viewer, Rerun and Foxglove at 95,658 episodes: not run. A LeRobot folder of 259 episodes failed to open in
  Rerun in Feb 2026 (https://github.com/rerun-io/rerun/issues/12642, now closed, fix not checked).
- Vendor time savings ("90% debugging time saved") and undated pages.
- AV teams' real scale and hours: only talks and vendor pages were found, no engineer's own numbers.
