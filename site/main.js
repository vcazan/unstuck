import { TextMorph } from "./vendor/torph.mjs";

const ease = "cubic-bezier(0.16, 1, 0.3, 1)";

function morph(element, duration = 500) {
  const text = new TextMorph({ element, duration, ease });
  text.update(element.textContent.trim());
  return text;
}

document.documentElement.classList.add("js");

// Only what's still below the fold waits to be revealed, so a slow or failed script never hides the page.
const reveal = new IntersectionObserver(
  (entries) => {
    for (const entry of entries) {
      if (!entry.isIntersecting) continue;
      entry.target.classList.replace("pending", "seen");
      reveal.unobserve(entry.target);
    }
  },
  { rootMargin: "0px 0px -8% 0px" },
);
for (const element of document.querySelectorAll("[data-reveal]")) {
  if (element.getBoundingClientRect().top < innerHeight) continue;
  element.classList.add("pending");
  reveal.observe(element);
}

const nav = document.querySelector(".nav");
new IntersectionObserver(([entry]) => nav.classList.toggle("scrolled", !entry.isIntersecting)).observe(
  document.getElementById("top"),
);

const demo = document.getElementById("demo");
if (demo) {
  const title = morph(document.getElementById("demo-title"));
  const subtitle = morph(document.getElementById("demo-sub"));
  const cpu = morph(document.getElementById("demo-cpu"), 700);
  const needs = document.getElementById("demo-needs");
  const calm = document.getElementById("demo-calm");
  const fresh = document.getElementById("demo-new");
  const result = document.getElementById("demo-result");
  const reset = document.getElementById("demo-reset");
  const leaf = calm.querySelector(".leaf");
  const outcomes = {
    end: { state: "ended", cpu: "12", text: "Safari kept running. Only the stuck process ended." },
    leave: { state: "left", cpu: "47", text: "Left alone. Unstuck won't ask about it again today." },
  };
  let spins = 0;
  let clearing;

  const reachable = (element, on) => {
    element.inert = !on;
    element.setAttribute("aria-hidden", String(!on));
  };
  reachable(calm, false);

  demo.addEventListener("click", (event) => {
    const button = event.target.closest("[data-act]");
    if (!button || demo.dataset.state !== "needs") return;
    const outcome = outcomes[button.dataset.act];
    clearTimeout(clearing);
    demo.dataset.state = outcome.state;
    title.update("All calm");
    subtitle.update("Watching for stuck apps");
    cpu.update(outcome.cpu);
    reachable(needs, false);
    reachable(calm, true);
    leaf.tabIndex = 0;
    fresh.setAttribute("aria-hidden", String(outcome.state !== "ended"));
    result.textContent = outcome.text;
    result.classList.add("shown");
    reset.classList.add("shown");
    reset.tabIndex = 0;
    reset.focus({ preventScroll: true });
  });

  reset.addEventListener("click", () => {
    // The card comes back in from the top, the way a new issue arrives in the app.
    needs.style.transition = "none";
    needs.style.transform = "translateY(-14px)";
    needs.getBoundingClientRect();
    needs.style.transition = "";
    needs.style.transform = "";
    demo.dataset.state = "needs";
    title.update("1 thing needs you");
    subtitle.update("Your call: quit it or leave it");
    cpu.update("47");
    reachable(needs, true);
    reachable(calm, false);
    leaf.tabIndex = -1;
    fresh.setAttribute("aria-hidden", "true");
    result.classList.remove("shown");
    clearing = setTimeout(() => (result.textContent = ""), 400);
    reset.classList.remove("shown");
    reset.tabIndex = -1;
    needs.querySelector("[data-act]").focus({ preventScroll: true });
  });

  leaf.addEventListener("click", () => {
    spins += 1;
    leaf.style.transform = `rotate(${spins * 360}deg)`;
  });
}

const tablist = document.querySelector('[role="tablist"]');
if (tablist) {
  const tabs = [...tablist.querySelectorAll('[role="tab"]')];
  const panels = tabs.map((tab) => document.getElementById(tab.getAttribute("aria-controls")));

  const select = (index, focus) => {
    tablist.dataset.active = String(index);
    tabs.forEach((tab, i) => {
      const on = i === index;
      tab.setAttribute("aria-selected", String(on));
      tab.tabIndex = on ? 0 : -1;
      panels[i].toggleAttribute("data-inactive", !on);
      panels[i].inert = !on;
    });
    if (focus) tabs[index].focus();
  };

  tabs.forEach((tab, i) => tab.addEventListener("click", () => select(i, false)));
  tablist.addEventListener("keydown", (event) => {
    const current = tabs.indexOf(document.activeElement);
    const targets = { ArrowRight: current + 1, ArrowLeft: current - 1, Home: 0, End: tabs.length - 1 };
    if (current < 0 || !(event.key in targets)) return;
    event.preventDefault();
    select((targets[event.key] + tabs.length) % tabs.length, true);
  });
  select(0, false);
}

for (const button of document.querySelectorAll("[data-copy]")) {
  const source = document.getElementById(button.dataset.copy);
  const label = morph(button.querySelector(".copy-label"), 350);
  let timer;

  button.addEventListener("click", async () => {
    clearTimeout(timer);
    try {
      await navigator.clipboard.writeText(source.textContent.trim());
      button.classList.add("done");
      button.setAttribute("aria-label", "Copied");
      label.update("Copied");
    } catch {
      getSelection().selectAllChildren(source);
      label.update("Press ⌘C");
    }
    timer = setTimeout(() => {
      button.classList.remove("done");
      button.setAttribute("aria-label", "Copy command");
      label.update("Copy");
    }, 2000);
  });
}
