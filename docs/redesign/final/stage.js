"use strict";
// Live multi-device stage for the combined Best-of-Both Reader prototype.
// Supports hash deep links like #pair-reentry, #mac-check, #iphone-review, #mac-wrap.
const $ = (s) => document.querySelector(s), scene = $("#scene"), root = document.documentElement;
const SIZE = { mac: [1240, 800], ipad: [1180 + 40, 820 + 40], iphone: [393 + 22, 852 + 22], android: [360 + 16, 780 + 16] };
const KEY = "reader-final-2";
const LEARN = ["reentry", "check", "wrap", "review"];
const real = matchMedia("(max-width:760px)").matches, droid = /Android/i.test(navigator.userAgent);
const [hashShow, hashMoment] = location.hash.slice(1).split("-");
let show = hashShow;
if (real) { root.classList.add("real"); if (!["iphone", "android"].includes(show)) show = droid ? "android" : "iphone"; }
else if (!SIZE[show] && show !== "all" && show !== "pair") show = "pair";

let moment = hashMoment && document.querySelector(`[data-m="${CSS.escape(hashMoment)}"]`) ? hashMoment : "reentry";
let book = ["reentry", "check", "wrap"].includes(moment) ? "darwin" : null;
let offline = false, upright = false, slim = false, theme = "light";
const devs = {}, up = new Set();

function add(d) {
  if (devs[d]) return;
  const el = document.createElement("div");
  el.className = "dev " + d;
  el.innerHTML = '<div class="shell"></div>';
  const f = document.createElement("iframe");
  f.title = { mac: "Reader on a Mac", ipad: "Reader on an iPad", iphone: "Reader on an iPhone", android: "Reader on an Android phone" }[d];
  f.src = `/app?device=${d}${real ? "" : "&framed"}`;
  el.firstChild.append(f);
  scene.append(el);
  devs[d] = { el, f };
}

const live = () => (show === "all" ? Object.keys(SIZE) : show === "pair" ? ["mac", "iphone"] : [show]);
const send = (d, m) => devs[d]?.f.contentWindow.postMessage(m, location.origin);

function layout() {
  const W = scene.clientWidth, H = scene.clientHeight;
  const size = (d) => (d === "ipad" && upright ? [SIZE.ipad[1], SIZE.ipad[0]] : d === "mac" && slim && show === "mac" ? [780, 800] : SIZE[d]);
  const put = (d, x, y, k) => {
    const [w, h] = size(d);
    devs[d].el.style.cssText = `width:${w}px;height:${h}px;transform:translate(${x}px,${y}px) scale(${k})`;
  };
  if (real) return;
  if (show === "pair") {
    const full = 1240 + 36 + 415, k = Math.min((W - 44) / full, (H - 16) / 874, 1.25);
    const x = (W - full * k) / 2;
    put("mac", x, (H - 800 * k) / 2, k);
    put("iphone", x + 1276 * k, (H - 874 * k) / 2, k);
  } else if (show === "all") {
    const left = 690, macK = left / SIZE.mac[0], macH = SIZE.mac[1] * macK, padK = 560 / SIZE.ipad[0], padH = SIZE.ipad[1] * padK, tall = macH + 26 + padH, phK = 0.83, ip = SIZE.iphone.map((v) => v * phK), an = SIZE.android.map((v) => v * phK), full = left + 44 + ip[0] + 34 + an[0], k = Math.min((W - 40) / full, (H - 16) / tall, 1.6), x0 = (W - full * k) / 2, y0 = (H - tall * k) / 2;
    put("mac", x0, y0, macK * k); put("ipad", x0 + ((left - 560) / 2) * k, y0 + (macH + 26) * k, padK * k);
    put("iphone", x0 + (left + 44) * k, y0 + ((tall - ip[1]) / 2) * k, phK * k); put("android", x0 + (left + 44 + ip[0] + 34) * k, y0 + ((tall - an[1]) / 2) * k, phK * k);
  } else {
    const [w, h] = size(show), k = Math.min((W - 36) / w, (H - 14) / h, 1.25);
    put(show, (W - w * k) / 2, (H - h * k) / 2, k);
  }
}

function paint() {
  live().forEach(add);
  for (const [d, { el }] of Object.entries(devs)) el.hidden = !live().includes(d);
  document.querySelectorAll("[data-show]").forEach((b) => b.setAttribute("aria-pressed", String(b.dataset.show === show)));
  document.querySelectorAll("[data-m]").forEach((b) => b.setAttribute("aria-pressed", String(b.dataset.m === moment)));
  document.querySelectorAll("[data-b]").forEach((b) => b.setAttribute("aria-pressed", String(b.dataset.b === book)));
  $("#offline").setAttribute("aria-checked", String(offline));
  root.dataset.theme = theme;
  $("#theme").textContent = theme === "dark" ? "Light" : "Dark";
  const s = $("#shape");
  s.hidden = real || !["mac", "ipad"].includes(show);
  s.textContent = show === "ipad" ? (upright ? "Turn sideways" : "Turn upright") : slim ? "Widen window" : "Narrow window";
  layout();
}

const demo = (d) => {
  if (!devs[d]) return;
  devs[d].last = moment + ":" + book;
  send(d, { moment, book, ask: show === "all" });
};

function play(m) {
  moment = m;
  if (["reentry", "check", "wrap"].includes(m)) book = "darwin";
  else if (["library", "notes", "review"].includes(m)) book = null;
  else book ||= "darwin";
  paint();
  live().forEach((d) => up.has(d) && demo(d));
}

$("#devices").onclick = (e) => {
  const d = e.target.closest("button")?.dataset.show;
  if (!d) return;
  if (real && d !== show) { devs[show]?.el.remove(); up.delete(show); delete devs[show]; }
  show = d;
  paint();
  live().forEach((dev) => { if (up.has(dev) && devs[dev].last !== moment + ":" + book) demo(dev); });
};

$("footer").onclick = (e) => {
  const btn = e.target.closest("button");
  if (!btn) return;
  if (btn.dataset.m) play(btn.dataset.m);
  if (btn.dataset.b) {
    book = btn.dataset.b;
    play(["word", "sentence", "argument", "write", "listen"].includes(moment) ? moment : "read");
  }
};

$("#theme").onclick = () => {
  theme = theme === "dark" ? "light" : "dark";
  paint();
  live().forEach((d) => up.has(d) && send(d, { theme }));
};

$("#offline").onclick = () => {
  offline = !offline;
  paint();
  Object.keys(devs).forEach((d) => send(d, { offline }));
};

const drawer = (open) => {
  $("#rationale").hidden = !open;
  $("#why").setAttribute("aria-expanded", String(open));
  if (open) $("#unwhy").focus();
};
$("#why").onclick = () => drawer($("#rationale").hidden);
$("#unwhy").onclick = () => { drawer(false); $("#why").focus(); };
addEventListener("keydown", (e) => { if (e.key === "Escape" && !$("#rationale").hidden) drawer(false); });

$("#reset").onclick = () => {
  localStorage.removeItem(KEY);
  scene.replaceChildren();
  for (const d in devs) delete devs[d];
  up.clear();
  theme = "light";
  offline = false;
  play("reentry");
};

$("#shape").onclick = () => { if (show === "ipad") upright = !upright; else slim = !slim; paint(); };

if (real) {
  const b = document.createElement("button");
  b.textContent = "Moments";
  b.onclick = () => { root.classList.toggle("more"); };
  $(".right").prepend(b);
}

addEventListener("message", (e) => {
  if (e.origin === location.origin && e.data?.up) {
    const d = e.data.up;
    if (devs[d]?.f.contentWindow !== e.source) return;
    up.add(d);
    send(d, { offline, theme });
    if (moment !== "library") demo(d);
  }
});

addEventListener("storage", (e) => {
  if (e.key === KEY && e.newValue) {
    const s = JSON.parse(e.newValue);
    const t = s.theme || theme;
    const o = !!s.offline;
    if (t !== theme || o !== offline) { theme = t; offline = o; paint(); }
  }
});

try {
  const s = JSON.parse(localStorage.getItem(KEY) || "{}");
  theme = s.theme || "light";
  offline = !!s.offline;
} catch {}

addEventListener("resize", layout);
paint();
