# uirace: ui-toy-benchmark on an M4

The same window as [ui-toy-benchmark](https://github.com/webprofusion/ui-toy-benchmark), as an omxcode app, against its Rust apps
(Rune, GPUI Kit). Apple M4, macOS 27.2.1, 144 Hz screen, 2026-12-27; medians, runs interleaved (`race.py`), all three as app
bundles. Every run: `m4-2026-12-27.json`.

| | omxcode | Rune | GPUI Kit |
|---|---|---|---|
| Stress, 200 cards moving: frames a second | 143.9 | 143.7 | 143.9 |
| Stress: CPU | **20.7 %** | 65.8 % | 66.4 % |
| Stress: slow frames (p99) | **7.01 ms** | 9.57 ms | 7.26 ms |
| Stress: building a frame | **132 µs** | 272 µs | 431 µs |
| Meters, 32 moving: CPU | **18.3 %** | 44.5 % | 37.8 % |
| Launch to first frame | 191 ms | **163 ms** | 203 ms |
| Memory (footprint, stress) | 115 MB | **96 MB** | 101 MB |
| CPU at rest | 0.2 % | **0.1 %** | **0.1 %** |
| App on disk | **14 MB** | 50 MB | 16 MB |

What to know: omxcode's app places its boxes itself, the others run a flexbox layout, so part of the CPU and build gap is that.
All three reach the screen's rate, so frames a second say nothing here. GPUI's first frame is counted up to one refresh (7 ms)
later than the other two's. "p95" on stress is a tie with GPUI (6.99 to 6.96 ms). CushtyUI (C#) was not raced: its Mac build is
untested by its author.
