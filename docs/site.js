if (location.hostname === "abhisheksreesaila.github.io") { location.replace("https://omxlabs.tech" + location.pathname + location.search + location.hash); }
// Shared by omxcode's deeper pages: helpers, copy buttons and view switches. The pages read the same without it.
(() => {
  const $ = (s, r = document) => r.querySelector(s), $$ = (s, r = document) => [...r.querySelectorAll(s)];
  window.omx = { $, $$, reduce: matchMedia("(prefers-reduced-motion: reduce)").matches };

  // copy buttons
  document.addEventListener("click", e => { const b = e.target.closest("[data-copy]"); if (!b) return;
    navigator.clipboard?.writeText($(b.dataset.copy).textContent).then(() => { b.textContent = "copied"; setTimeout(() => b.textContent = "copy", 1600); }); });

  // a switch: one button on at a time; onPick gets its number
  window.omx.seg = (seg, onPick) => {
    const bs = $$("button", seg);
    const pick = (i, user) => { bs.forEach((b, j) => { b.classList.toggle("on", i === j); b.setAttribute("aria-pressed", i === j); }); onPick(i, user); };
    bs.forEach((b, i) => b.addEventListener("click", () => pick(i, true)));
    return pick;
  };
})();
