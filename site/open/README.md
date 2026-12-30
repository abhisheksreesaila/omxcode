# Open in omxplorer

Not online yet: it lives outside `docs/`, which GitHub Pages publishes on every push. Moving it back to `docs/open` publishes it (the owner's yes first).

`index.html` and `badge.svg` go to `https://omxlabs.tech/open/`. GitHub READMEs and Hugging Face dataset cards strip `omxplorer://` links, so
a button there points at this page, and the page's button opens the app.

For a README or a dataset card (put your dataset's name in):

```markdown
[![Open in omxplorer](https://omxlabs.tech/open/badge.svg)](https://omxlabs.tech/open/?hf=owner/name)
```

One episode: `https://omxlabs.tech/open/?hf=owner/name&episode=18124`.

Not live yet. Publish it after the Linux download that knows these links is on the release: the page's Download button gives that file.

Check: `pixi run python tests/test_open_page.py` (headless Chromium).
