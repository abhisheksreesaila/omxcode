// Step through an app's screens: each button names a picture and the line under it. Without this script the first screen still shows.
document.querySelectorAll(".tour[data-steps]").forEach(tour => {
  const img = tour.querySelector(".screen img"), title = tour.querySelector(".read b"), text = tour.querySelector(".read span");
  const tabs = [...tour.querySelectorAll(".seg button")];
  tabs.forEach(b => b.onclick = async () => {
    tabs.forEach(t => t.setAttribute("aria-pressed", String(t === b)));
    const next = new Image();
    next.src = b.dataset.src;
    await next.decode().catch(() => {});                       // swap once it can be drawn, so the frame never goes blank
    if (b.getAttribute("aria-pressed") !== "true") return;     // another step was picked meanwhile
    img.src = b.dataset.src;
    img.alt = b.dataset.alt;
    title.textContent = b.dataset.title;
    text.textContent = b.dataset.text;
  });
});
