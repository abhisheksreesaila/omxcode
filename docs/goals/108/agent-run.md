# An agent with only the agents' page (goal 108 M5)

Result: worked

30 December 2026. Gemini 4 Neon was given `docs/omxconsole-llms.txt`, an `omxc` command and a service on a home of its own
(MAX 26.8, no GPU: another project had both), and told to read nothing else about omxconsole.

It searched, picked HuggingFaceTB/SmolLM2-135M-Instruct because its `fit` was `ok`, pulled it (exit 0), made a key without
printing it, and called `/v1/chat/completions` with curl: HTTP 200, "The capital of France is Paris. …" (40 tokens). From
search replies alone it said why three models would not run: 975 GB needed with 40.3 GB free; FP8 files need a GPU; GGUF
files aren't used. It described sharing with a colleague's laptop correctly (ask first, a key of their own, `omxc share`,
copy the certificate at `ca_path`, never turn checking off); it was told not to run that part.

What it found missing, now on the page: the first minute, when nothing is known yet and `warnings` says so; that a machine
without a GPU works too; which field holds the key; that a base model isn't a chat model; the curl timeout; what each
command takes; `suggestions`; the port for sharing. The page was changed after this run and not tried again by an agent.
