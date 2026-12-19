// The pace example on the home page. Same rule as the iPhone app: red at 5 points or more ahead.
(() => {
  const root = document.getElementById("pace");
  const time = document.getElementById("pace-time"), left = document.getElementById("pace-left");
  const arc = root.querySelector(".arc"), tick = root.querySelector(".tick");
  const value = root.querySelector(".value"), result = root.querySelector(".result");
  const fill = (text, values) => text.replace(/\{(\w+)\}/g, (_, key) => values[key]);
  const update = () => {
    const minutes = Number(time.value), remaining = Number(left.value);
    const even = minutes / 3, ahead = even - remaining;
    const state = ahead >= 5 ? "over" : ahead <= -5 ? "under" : "even";
    arc.setAttribute("stroke-dasharray", `${remaining} 200`);
    arc.style.opacity = remaining ? 1 : 0;
    tick.setAttribute("transform", `rotate(${135 + 2.7 * even} 60 60)`);
    value.textContent = `${remaining}%`;
    root.classList.toggle("over", state === "over");
    const values = { h: Math.floor(minutes / 60), m: minutes % 60, left: remaining, even: Math.round(even), diff: Math.round(Math.abs(ahead)) };
    time.setAttribute("aria-valuetext", fill(root.dataset.time, values));
    document.getElementById("pace-time-out").textContent = fill(root.dataset.time, values);
    document.getElementById("pace-left-out").textContent = `${remaining}%`;
    result.textContent = fill(root.dataset[state], values);
  };
  time.addEventListener("input", update);
  left.addEventListener("input", update);
  update();
})();
