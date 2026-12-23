// The cover's replay: which tools an agent has at each step, read from the recording (img/host/trace.json).
(() => {
  const box = document.querySelector("#replay"), tabs = [...box.querySelectorAll(".seg button")], shots = [...box.querySelectorAll(".screen img")];
  const title = box.querySelector(".read b"), names = box.querySelector(".names");
  fetch("img/host/trace.json").then(r => { if (!r.ok) throw Error("no trace"); return r.json(); }).then(({ screens, stale_call }) => {
    box.classList.add("ready");
    const start = new Set(screens[0].tools);
    const show = i => {
      tabs.forEach((b, k) => b.setAttribute("aria-pressed", String(k === i)));
      shots.forEach((s, k) => s.hidden = k !== (i === 1 ? 1 : 0));
      title.textContent = `The agent has ${screens[i].tools.length} tools`;
      const added = screens[i].tools.filter(t => !start.has(t));
      names.textContent = i === 1 ? "New: " + added.join(", ") : i === 2 ? `It tried ${stale_call.name} again. The app refused.` : "Open Settings to see what it gains.";
    };
    tabs.forEach((b, i) => b.onclick = () => show(i));
  }).catch(() => { box.querySelector(".seg").hidden = true; names.textContent = "The recording couldn’t load. The tool lists are linked below."; });
})();
