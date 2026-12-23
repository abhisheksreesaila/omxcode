// The cover's three screens: find a model, keep it, run it.
(() => {
  const box = document.querySelector("#tour"), tabs = [...box.querySelectorAll(".seg button")], shots = [...box.querySelectorAll(".screen img")];
  box.classList.add("ready");
  const title = box.querySelector(".read b"), text = box.querySelector(".read span");
  const SAY = [["See what fits first", "Each result shows how much graphics memory the model needs."],
               ["Everything in one list", "The models on your computer, and the space each one takes."],
               ["Copy the address", "Your model is running. Paste the address into another app."]];
  tabs.forEach((b, i) => b.onclick = () => {
    tabs.forEach((t, k) => t.setAttribute("aria-pressed", String(k === i)));
    shots.forEach((s, k) => s.hidden = k !== i);
    [title.textContent, text.textContent] = SAY[i];
  });
})();
