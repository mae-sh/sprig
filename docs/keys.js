(() => {
  const panels = {
    search: { width: 1428, height: 878, alt: "sprig’s Search showing apps and files that match “cal”" },
    actions: { width: 1268, height: 710, alt: "sprig’s panel offering Proofread, Shorter, Explain and other actions for the selected text" },
  };
  const keys = [...document.querySelectorAll("[data-panel]")];
  const space = document.querySelector(".space");
  const panel = document.getElementById("panel");
  const status = document.querySelector(".status");
  const still = matchMedia("(prefers-reduced-motion: reduce)");
  let release;
  new Image().src = "img/actions.png";

  function showPanel(name) {
    for (const key of keys) {
      const held = key.dataset.panel === name;
      key.classList.toggle("down", held);
      key.setAttribute("aria-pressed", held);
    }
    space.classList.add("down");
    clearTimeout(release);
    release = setTimeout(() => space.classList.remove("down"), 160);
    Object.assign(panel, panels[name], { src: `img/${name}.png` });
    status.textContent = `Showing ${panels[name].alt}`;
    if (!still.matches) {
      panel.animate({ transform: ["scale(.965)", "none"] }, { duration: 220, easing: "cubic-bezier(.2, .9, .3, 1)" });
    }
  }

  for (const key of keys) {
    key.disabled = false;
    // Space on a focused key is a click too: with ⌥ held it means ⌥ Space, whichever key has focus.
    key.addEventListener("click", (event) => {
      showPanel(event.detail === 0 && event.altKey ? "actions" : key.dataset.panel);
    });
  }
  document.querySelector(".hint").hidden = false;

  // ⌥ Space works for real while the panel is in view. macOS keeps ⌘ Space for itself.
  addEventListener("keydown", (event) => {
    if (event.code !== "Space" || !event.altKey || event.metaKey || event.ctrlKey || event.shiftKey) return;
    if (event.repeat || event.defaultPrevented || event.target.closest?.("button, a")) return;
    const { top, bottom } = panel.getBoundingClientRect();
    if (bottom < 0 || top > innerHeight) return;
    event.preventDefault();
    showPanel("actions");
  });

  const copy = document.querySelector(".copy");
  if (navigator.clipboard?.writeText) {
    let reset;
    copy.hidden = false;
    copy.addEventListener("click", async () => {
      try {
        await navigator.clipboard.writeText(document.getElementById("commands").textContent);
        copy.textContent = "Copied";
      } catch {
        copy.textContent = "Couldn’t copy. Select the commands instead";
      }
      status.textContent = copy.textContent;
      clearTimeout(reset);
      reset = setTimeout(() => (copy.textContent = "Copy commands"), 2500);
    });
  }
})();
