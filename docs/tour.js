// Step through an app's screens: each button names a picture and the line under it. Without this script the first screen still shows.
document.querySelectorAll(".tour[data-steps]").forEach(tour => {
  const img = tour.querySelector(".screen img"), title = tour.querySelector(".read b"), text = tour.querySelector(".read span");
  const tabs = [...tour.querySelectorAll(".seg button")], mark = on => tabs.forEach(t => t.setAttribute("aria-pressed", String(t === on)));
  let shown = tabs[0], wanted = shown;
  tour.classList.add("ready");
  tabs.forEach(b => b.onclick = async () => {
    mark(wanted = b);
    const next = new Image();
    next.src = b.dataset.src;
    const drawn = await next.decode().then(() => true, () => false);   // swap once it can be drawn, so the frame never goes blank
    if (wanted !== b) return;                                          // another step was picked meanwhile
    if (!drawn) return mark(wanted = shown);                           // the picture didn't load: stay on the step that's showing
    shown = b;
    img.src = b.dataset.src;
    img.alt = b.dataset.alt;
    title.textContent = b.dataset.title;
    text.textContent = b.dataset.text;
  });
});
