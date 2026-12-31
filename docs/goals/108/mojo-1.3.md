# omxconsole on Mojo 1.3 (goal 108 M7)

Result: works on its own branch (30 December 2026). The console, consoled and omxc build; test_consoled_paths, gpu_visible, compat and serve pass; checks M3, M4 and M5 pass; the h2c attack is refused, directly and through Caddy. Not tried: a graphics card, the Mac, the console window by eye. Neon: NEEDS WORK (4 must-fix, fixed below), then PASS.

Branch `omxconsole-mojo-1-3` = `omx-e1-engine` (the framework on Mojo 1.3, Flare 0.14.1, omxcore f3908df; this branch has gone on to 548d1224) + `omxconsole-1-0`.
It can land only after `omx-e1-engine` does.

What building didn't catch and running did:

1. **A null pointer stops the program.** `libc.poll(0, 0, ms)`, how the framework sleeps, built a Pointer from address 0;
   1.3 aborts there. `omx-e1-engine` had already fixed it (cd1ff14c).
2. **Flare 0.14 lost the first five headers.** Its HeaderMap keeps them in fields of their own; mojoui read the private list
   `_keys`, which holds only the rest. In `mojoui/serve.mojo` no API key, cookie or X-Forwarded-For reached an app; in
   `mojoui/http_flare.mojo` no Location or Content-Length came back, so a Hugging Face download that is sent on to another
   server fails (`test_serve` shows it: 302 on the old code). Fixed here with `len()`, `name_at()` and `value_at()`. (`omx-e1-engine` had both faults as of
   cd1ff14c and fixed them in 6b5489f3: on `mojoui.serve` a call from the network could look local.)
3. Source changes: `String.find()` returns an Optional, `CStringSpan.unsafe_ptr()` is `.ptr()`, and an argument may not
   alias the value being assigned.
4. The h2c fix needs a patch of its own there (`vendor/patches/flare-0.14-h2c-and-pipeline.patch`). Neon
   read two faults in its first version (a waiting request behind another in one packet handled twice; bytes sent again to
   a client that reads slowly). Rewritten as the Mojo 1.2 branch does it. `test_serve` now sends such requests, but the
   first version passed it too: these two were fixed from reading the code, not from a failure seen.
5. On a Mac, `file_tail` looked functions up in a way that finds nothing there, so reading a log would end the program. An
   older fault, fixed on both branches; not run on a Mac.
