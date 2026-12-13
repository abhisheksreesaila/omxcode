# omxplorer

omxplorer is a workbench for robot learning data. It opens robot episodes, video, telemetry, ROS 2 bags, tables and
documents side by side, and does the heavy work on the GPU. It is agent native: every button on its screen is also a
tool an agent can call over MCP. It is written in Mojo on omxcode, the app framework in this repo. It runs on Linux
today. Mac builds are built and checked on CI Macs. A web copy is in progress.

## Big
- [Agent UI (AG-UI, A2UI & CopilotKit 2.0 parity)](Agent-UI.md)
- [Robot search](Robot-search.md)
- [ROS 2 bags](ROS-2-bags.md)
- [Video and telemetry](Video-and-telemetry.md)

## Medium
- [Any table](Any-table.md)
- [Models as plugins](Models-as-plugins.md)
- [Agent tools](Agent-tools.md)

## Small
- [Export to LeRobot](Export-to-LeRobot.md)
- [Learn from labels](Learn-from-labels.md)
- [Links](Links.md)
- [SQL](SQL.md)
- [Pivots](Pivots.md)
- [Sentence charts](Sentence-charts.md)
- [Learn deck](Learn-deck.md)
- [PDF and OCR](PDF-and-OCR.md)
- [Blur faces](Blur-faces.md)
- [Reels](Reels.md)
- [GPU video decode](GPU-video-decode.md)
- [Undo](Undo.md)

Each page has one screenshot, what the feature does, how to try it, and what is not there yet. Every number on a page
comes from a goal report in `docs/goals/`, named at the bottom of the page.

See [CHANGELOG.md](../../CHANGELOG.md) for framework release notes.
