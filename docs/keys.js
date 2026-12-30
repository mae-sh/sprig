const panels = {
  search: { width: 1428, height: 878, alt: "sprig’s Search showing apps and files that match “cal”" },
  actions: { width: 1268, height: 710, alt: "sprig’s panel offering Proofread, Shorter, Explain and other actions for the selected text" },
};
const modifiers = [...document.querySelectorAll("[data-panel]")];
const space = document.querySelector(".space");
let current = "search";
new Image().src = "img/actions.png";

function open(name) {
  current = name;
  for (const key of modifiers) {
    const held = key.dataset.panel === name;
    key.classList.toggle("down", held);
    key.setAttribute("aria-pressed", held);
  }
  space.classList.add("down");
  setTimeout(() => space.classList.remove("down"), 160);
  // A fresh element, so the opening animation plays again.
  const old = document.getElementById("panel");
  const panel = old.cloneNode();
  panel.src = `img/${name}.png`;
  panel.width = panels[name].width;
  panel.height = panels[name].height;
  panel.alt = panels[name].alt;
  old.replaceWith(panel);
}

for (const key of modifiers) key.addEventListener("click", () => open(key.dataset.panel));
space.addEventListener("click", () => open(current));
// ⌥ Space works for real here. macOS keeps ⌘ Space for itself.
addEventListener("keydown", (event) => {
  if (event.code !== "Space" || !event.altKey || event.repeat) return;
  event.preventDefault();
  open("actions");
});

const copy = document.querySelector(".copy");
if (navigator.clipboard) {
  copy.hidden = false;
  copy.addEventListener("click", async () => {
    try {
      await navigator.clipboard.writeText(document.getElementById("commands").textContent);
      copy.textContent = "Copied";
    } catch {
      copy.textContent = "Couldn’t copy. Select the commands instead";
    }
    setTimeout(() => (copy.textContent = "Copy commands"), 2500);
  });
}
