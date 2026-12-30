# omxconsole on Mojo 1.3 (goal 108 M7)

Result: works on its own branch (30 December 2026). The console, consoled and omxc build; test_consoled_paths, gpu_visible, compat and serve pass; checks M3, M4 and M5 pass; the h2c attack is refused, directly and through Caddy. Not tried: a graphics card, the Mac, the console window by eye. The header fix below has tests but no outside review.

Branch `omxconsole-mojo-1-3` = `omx-e1-engine` (the framework on Mojo 1.3, Flare 0.14.1, omxcore f3908df) + `omxconsole-1-0`.
It can land only after `omx-e1-engine` does.

What building didn't catch and running did:

1. **A null pointer stops the program.** `libc.poll(0, 0, ms)`, how the framework sleeps, built a Pointer from address 0;
   1.3 aborts there. `omx-e1-engine` had already fixed it (cd1ff14c).
2. **Flare 0.14 lost the first five request headers.** Its HeaderMap keeps them in fields of their own; `mojoui/serve.mojo`
   read the private list `_keys`, which holds only the rest. No API key, cookie or X-Forwarded-For reached an app.
   Fixed here with `len()`, `name_at()` and `value_at()`. **`omx-e1-engine` still has this fault** (mojoui/serve.mojo, two
   places, as of cd1ff14c): every app on `mojoui.serve` needs the fix, or a call from the network can look local.
3. Source changes: `String.find()` returns an Optional, `CStringSpan.unsafe_ptr()` is `.ptr()`, and an argument may not
   alias the value being assigned.
4. The h2c fix needs a patch of its own there (`vendor/patches/flare-0.14-h2c-and-pipeline.patch`).
