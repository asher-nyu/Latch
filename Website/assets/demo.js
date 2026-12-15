// The illustration only switches between fixed examples. No fields accept input.
const demo = document.querySelector(".preview");
const group = demo.querySelector(".modes");
const replay = demo.querySelector(".again");
const modes = [...group.querySelectorAll("button")];
const statusLine = demo.querySelector("[role=status]");
const action = demo.querySelector(".sign-in");
const reduced = matchMedia("(prefers-reduced-motion: reduce)");
let timer;

function show(step) {
  demo.dataset.step = step;
  action.textContent = step === "username" ? "Continue" : "Sign in";
  demo.classList.remove("run");
  // Restart the fill effect on a manual replay, even for the same example.
  if (!reduced.matches) {
    void demo.offsetWidth;
    demo.classList.add("run");
  }
}

function start(mode) {
  clearTimeout(timer);
  for (const choice of modes) {
    choice.setAttribute("aria-pressed", String(choice.dataset.mode === mode));
  }
  if (mode === "split") {
    statusLine.textContent = "Latch fills an email on the first page. After you continue, it fills the password on the second page.";
    show("username");
    timer = setTimeout(() => show("password"), 2400);
  } else {
    statusLine.textContent = "Latch fills the sample email and password on the same page. You choose when to sign in.";
    show("login");
  }
}

group.hidden = false;
replay.hidden = false;
for (const choice of modes) {
  choice.addEventListener("click", () => start(choice.dataset.mode));
}
replay.addEventListener("click", () => start(demo.dataset.step === "login" ? "login" : "split"));
start("login");
