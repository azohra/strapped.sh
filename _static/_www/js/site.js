function selectRecipe(tab) {
  const tabs = tab.closest('[role="tablist"]').querySelectorAll('[role="tab"]');
  for (const other of tabs) {
    const selected = other === tab;
    other.setAttribute("aria-selected", String(selected));
    other.tabIndex = selected ? 0 : -1;
    document.getElementById(other.getAttribute("aria-controls")).hidden = !selected;
  }
}

function initRecipeTabs() {
  const list = document.querySelector('.recipe-tabs[role="tablist"]');
  if (!list) return;
  const tabs = [...list.querySelectorAll('[role="tab"]')];

  list.addEventListener("click", (event) => {
    const tab = event.target.closest('[role="tab"]');
    if (tab) selectRecipe(tab);
  });

  list.addEventListener("keydown", (event) => {
    const step = { ArrowRight: 1, ArrowLeft: -1 }[event.key];
    const index = tabs.indexOf(document.activeElement);
    if (!step || index < 0) return;
    event.preventDefault();
    const next = tabs[(index + step + tabs.length) % tabs.length];
    selectRecipe(next);
    next.focus();
  });
}

function initViewToggles() {
  for (const toggle of document.querySelectorAll(".view-toggle")) {
    const script = toggle.closest(".script");
    toggle.addEventListener("click", (event) => {
      const button = event.target.closest("button[data-view]");
      if (!button) return;
      for (const other of toggle.querySelectorAll("button[data-view]")) {
        other.setAttribute("aria-pressed", String(other === button));
      }
      for (const panel of script.querySelectorAll("[data-view-panel]")) {
        panel.hidden = panel.dataset.viewPanel !== button.dataset.view;
      }
    });
  }
}

async function copyText(text) {
  if (navigator.clipboard && window.isSecureContext) {
    await navigator.clipboard.writeText(text);
    return;
  }
  const field = document.createElement("textarea");
  field.value = text;
  field.setAttribute("readonly", "");
  field.className = "sr-only";
  document.body.append(field);
  field.select();
  const copied = document.execCommand("copy");
  field.remove();
  if (!copied) throw new Error("copy refused");
}

function initCopyButtons() {
  for (const button of document.querySelectorAll(".copy")) {
    const command = button.closest(".command").querySelector("code").textContent;
    button.setAttribute("aria-label", `Copy: ${command}`);
    button.addEventListener("click", async () => {
      try {
        await copyText(command);
        button.textContent = "Copied";
        button.dataset.state = "done";
      } catch {
        button.textContent = "Copy failed";
        button.dataset.state = "failed";
      }
      clearTimeout(button.resetTimer);
      button.resetTimer = setTimeout(() => {
        button.textContent = "Copy";
        delete button.dataset.state;
      }, 1800);
    });
  }
}

function initDocsToc() {
  const toc = document.getElementById("docs-toc");
  if (!toc) return;
  const desktop = window.matchMedia("(min-width: 901px)");
  const sync = () => {
    toc.open = desktop.matches;
  };
  sync();
  desktop.addEventListener("change", sync);
  toc.addEventListener("click", (event) => {
    if (!desktop.matches && event.target.closest("a")) {
      toc.open = false;
    }
  });
}

initRecipeTabs();
initViewToggles();
initCopyButtons();
initDocsToc();
