# uirace: ui-toy-benchmark on an M4

The same window as [ui-toy-benchmark](https://github.com/webprofusion/ui-toy-benchmark), as an omxcode app, against its Rust apps
(Rune, GPUI Kit). Apple M4, macOS 27.2.1, 144 Hz screen, 2026-12-27; medians, runs interleaved (`race.py`), all three as app
bundles. Every run: `m4-2026-12-27.json`
(its `size_mb` is the binary alone; `race.py` now weighs the whole app). The host's first-picture code changed after these runs;
the race is to be run again on an unlocked screen.

| | omxcode | Rune | GPUI Kit |
|---|---|---|---|
| Stress, 200 cards moving: frames a second | 143.9 | 143.7 | 143.9 |
| Stress: CPU | **20.7 %** | 65.8 % | 66.4 % |
| Stress: slow frames (p99) | **7.01 ms** | 9.57 ms | 7.26 ms |
| Stress: building a frame | **132 µs** | 272 µs | 431 µs |
| Meters, 32 moving: CPU | **18.3 %** | 44.5 % | 37.8 % |
| Launch to first picture | 191 ms (to be raced again) | **163 ms** | 203 ms |
| Launch to answering input | to be raced again | **163 ms** | 203 ms |
| Memory (footprint, stress) | 115 MB | **96 MB** | 101 MB |
| CPU at rest | 0.16 % | 0.11 % | **0.05 %** |
| App on disk (whole .app, 1 MB = 1e6 bytes) | **15.1 MB** | 52.4 MB | 17.1 MB |

What to know: omxcode's app places its boxes itself, the others run a flexbox layout, so part of the CPU and build gap is that.
All three reach the screen's rate, so frames a second say nothing here. GPUI's first frame is counted up to one refresh (7 ms)
later than the other two's. omxcode draws its first picture before its main loop runs, so it answers input later than it
shows: Rune's and GPUI's first frames come from inside theirs, so for them the two are one. In a first look (locked screen, 5
starts, not a result) omxcode answered input at 239 ms, Rune at 190, GPUI at 224: Rune's real lead at opening is about 50 ms. "p95" on stress is a tie with GPUI (6.99 to 6.96 ms). CushtyUI (C#) was not raced: its Mac build is
untested by its author.
