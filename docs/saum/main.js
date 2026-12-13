"use strict";

const find = selector => document.querySelector(selector);
const all = selector => document.querySelectorAll(selector);
const install = find("#install");
const film = find("#film");
const video = find("video");
const surface = find("canvas");
const context = surface.getContext("2d");
const position = find("#position");
const toggle = find("#toggle");
const select = find("#clips");
const reducedMotion = matchMedia("(prefers-reduced-motion: reduce)");
let english = false;
let visible = false;
let timer;

const text = (chinese, translation) => english ? translation : chinese;
const label = (element, chinese, translation) => {
  element.setAttribute("aria-label", text(chinese, translation));
};
const icon = (element, name) => element.querySelector("use").setAttribute("href", `#${name}`);

const menu = find("#menu");
const menuOpen = () => menu.getAttribute("aria-expanded") === "true";
menu.onclick = () => {
  menu.setAttribute("aria-expanded", !menuOpen());
  if (menuOpen()) find("nav a").focus();
};
document.addEventListener("click", event => {
  if (!menu.contains(event.target)) menu.setAttribute("aria-expanded", false);
});
document.addEventListener("keydown", event => {
  if (event.key === "Escape" && menuOpen()) {
    menu.setAttribute("aria-expanded", false);
    menu.focus();
  }
});

const scenes = {
  now_playing: ["音乐与歌词", "Music & lyrics", 68],
  airpods_3d: ["AirPods 开盖与头戴式耳机", "AirPods case & AirPods Max", 38],
  workspace: ["七日日程", "Calendar", 46],
  downloads: ["下载进度", "Downloads", 78],
  airpods: ["佩戴、回盒与有线耳机", "Ear detection, case & wired audio", 36],
  usb_display: ["USB 与外接屏", "USB & displays", 66],
  power_battery: ["电源与电池", "Power & battery", 77],
  bluetooth_hid: ["蓝牙键鼠", "Bluetooth devices", 29],
  volume_hud: ["音量与亮度", "Volume & brightness", 44],
  privacy_drop: ["隐私提示与暂存托盘", "Privacy & Drop Shelf", 141],
  focus_network: ["专注与网络", "Focus & network", 121],
  notifications_schedule: ["通知与倒计时", "Notifications & timers", 35],
  weather: ["天气提醒", "Weather", 36],
};

const moments = {
  airpods_3d: [[38, "开盖", "Open case"], [85, "取出", "Lift out"], [114, "收进左翼", "Left wing"], [180, "AirPods Max", "AirPods Max"]],
  airpods: [[20, "单耳", "One ear"], [42, "双耳", "Both ears"], [65, "回盒", "Return"], [80, "合盖", "Closed"], [125, "有线耳机", "Wired"]]
};

const hotspots = [
  ["now_playing", 15, 45, 543, 36, 450, 72, 46, 68, "展开音乐卡片", "Expand player"],
  ["now_playing", 56, 87, 544, 422, 92, 82, 88, 104, "暂停", "Pause"],
  ["now_playing", 94, 117, 544, 422, 92, 82, 118, 137, "继续播放", "Resume"],
  ["now_playing", 126, 145, 544, 422, 92, 82, 88, 104, "暂停", "Pause"],
  ["now_playing", 56, 145, 654, 422, 96, 82, 146, 172, "切到下一首", "Next track"],
  ["now_playing", 56, 185, 908, 24, 86, 58, 186, 205, "收起", "Collapse"],
  ["workspace", 0, 27, 544, 32, 400, 64, 12, 46, "展开日程", "Open calendar"],
  ["workspace", 39, 57, 723, 125, 54, 65, 58, 74, "查看明天", "Tomorrow"],
  ["workspace", 68, 83, 669, 125, 54, 65, 84, 100, "回到今天", "Today"],
  ["workspace", 94, 133, 723, 125, 54, 65, 58, 74, "查看明天", "Tomorrow"],
  ["workspace", 39, 133, 967, 30, 60, 64, 134, 155, "收起", "Collapse"],
  ["downloads", 15, 57, 544, 32, 520, 64, 58, 80, "查看下载", "Show download"],
];

let scene;
let atlas;
let current = -1;
let stopAt;
let playing = false;
let sequence = 0;
let origin;
const frameMs = 40;
const tiles = new Int32Array(187);

function updateControls() {
  icon(toggle, playing ? "pause" : "play");
  label(toggle, playing ? "暂停录制回放" : "播放录制回放", playing ? "Pause recording" : "Play recording");
  const [chinese, translation] = scenes[scene];
  const actions = [...all("#hotspots button:not([hidden])")].map(button => button.getAttribute("aria-label"));
  const hint = !playing && actions.length
    ? text(` · 点按画面可${actions.join("、")}`, ` · Tap to ${actions.join(" / ").toLowerCase()}`) : "";
  find("#description").textContent = text(chinese, translation) + hint;
  select.value = scene;
  all("[data-clip]").forEach(button => button.setAttribute("aria-pressed", button.dataset.clip === scene));
}

function buildHotspots() {
  const markers = find("#moments");
  markers.hidden = !moments[scene];
  markers.replaceChildren(...(moments[scene] || []).map(([frame, chinese, translation]) => {
    const button = document.createElement("button");
    button.textContent = text(chinese, translation);
    button.dataset.frame = frame;
    button.onclick = () => {
      draw(frame);
      play(false);
    };
    return button;
  }));
  const container = find("#hotspots");
  container.replaceChildren();
  for (const [name, first, last, left, top, width, height, from, to, chinese, translation] of hotspots) {
    if (name !== scene) continue;
    const button = document.createElement("button");
    label(button, chinese, translation);
    button.dataset.first = first;
    button.dataset.last = last;
    button.style.left = `${(left-width/2)/surface.width*100}%`;
    button.style.top = `${(top-height/2)/surface.height*100}%`;
    button.style.width = `${width/surface.width*100}%`;
    button.style.height = `${height/surface.height*100}%`;
    button.onclick = () => {
      stopAt = to;
      draw(reducedMotion.matches ? to : from);
      play(!reducedMotion.matches);
    };
    container.append(button);
  }
}

function draw(number) {
  if (!atlas) return;
  const frames = capturedFrames[scene];
  if (number < current) current = -1;
  const changed = new Set();
  for (let index = current + 1; index <= number; index++) {
    const changes = frames[index];
    for (let pair = 0; pair < changes.length; pair += 2) {
      const slot = changes[pair];
      tiles[slot] = changes[pair + 1];
      changed.add(slot);
    }
  }
  const size = 64;
  const columns = atlas.naturalWidth / size;
  const slots = surface.width / size;
  for (const slot of changed) {
    const left = slot % slots * size;
    const top = Math.floor(slot / slots) * size;
    context.clearRect(left, top, size, size);
    context.drawImage(atlas, tiles[slot] % columns * size, Math.floor(tiles[slot] / columns) * size,
      size, size, left, top, size, size);
  }
  current = number;
  position.value = current;
  position.style.setProperty("--played", `${100 * current / Math.max(1, Number(position.max))}%`);
  find("output").value = `${(current * frameMs / 1000).toFixed(2)} s`;
  all("#moments button").forEach(button => {
    if (current === Number(button.dataset.frame)) button.setAttribute("aria-current", "true");
    else button.removeAttribute("aria-current");
  });
  all("#hotspots button").forEach(button => {
    button.hidden = current < Number(button.dataset.first) || current > Number(button.dataset.last);
  });
}

function tick() {
  const next = Math.floor((performance.now() - origin) / frameMs);
  if (next > stopAt) {
    draw(stopAt);
    play(false);
    return;
  }
  draw(next);
  timer = setTimeout(tick, Math.max(1, origin + (next + 1) * frameMs - performance.now()));
}

function schedule() {
  clearTimeout(timer);
  if (!playing || !visible || document.hidden || film.open || install.open) return;
  origin = performance.now() - current * frameMs;
  timer = setTimeout(tick, frameMs);
}

function play(enabled) {
  playing = enabled;
  schedule();
  updateControls();
}

function fadePreviousScene() {
  find(".outgoing")?.remove();
  if (!atlas || reducedMotion.matches) return;
  const previous = surface.cloneNode();
  previous.className = "outgoing";
  previous.setAttribute("aria-hidden", "true");
  previous.getContext("2d").drawImage(surface, 0, 0);
  surface.after(previous);
  const transition = previous.animate([{opacity: 1}, {opacity: 0}], {duration: 200, easing: "ease-out"});
  transition.onfinish = () => previous.remove();
}

async function loadScene(name, autoplay, start = 0) {
  const request = ++sequence;
  if (playing) {
    play(false);
    select.value = name;
  }
  const image = new Image();
  image.src = `captures/${name}.webp`;
  try {
    await image.decode();
  } catch {
    if (request !== sequence) return;
    select.value = scene || "";
    find("#description").textContent = text("录制加载失败，请重新选择场景。", "Could not load the recording. Select a scene to retry.");
    return;
  }
  if (request !== sequence) return;
  fadePreviousScene();
  scene = name;
  atlas = image;
  current = -1;
  stopAt = capturedFrames[name].length - 1;
  position.max = stopAt;
  buildHotspots();
  autoplay = autoplay && !reducedMotion.matches;
  draw(autoplay ? start : scenes[name][2]);
  play(autoplay);
}

function populateScenes() {
  select.replaceChildren(...Object.entries(scenes).map(([name, [chinese, translation]]) =>
    new Option(text(chinese, translation), name)));
  select.value = scene || "now_playing";
}

populateScenes();
loadScene("now_playing", false);
select.onchange = () => loadScene(select.value, !reducedMotion.matches);
all("[data-clip]").forEach(button => {
  const clip = button.dataset.clip;
  button.onclick = () => loadScene(clip, true, clip === "privacy_drop" ? 126 : 0);
});
position.oninput = () => {
  if (!atlas) return;
  draw(position.valueAsNumber);
  play(false);
};
toggle.onclick = () => {
  if (!atlas) return;
  stopAt = Number(position.max);
  if (current === stopAt) draw(0);
  play(!playing);
};
find("#restart").onclick = () => {
  if (!atlas) return;
  stopAt = Number(position.max);
  draw(0);
  play(true);
};
new IntersectionObserver(([entry]) => {
  visible = entry.isIntersecting;
  schedule();
}).observe(surface);
document.addEventListener("visibilitychange", schedule);
reducedMotion.onchange = () => {
  if (reducedMotion.matches && atlas) play(false);
};

all("[data-panel]").forEach(button => {
  button.onclick = () => {
    if (button.getAttribute("aria-pressed") === "true") return;
    all("[data-panel]").forEach(item => item.setAttribute("aria-pressed", item === button));
    const image = find(".capture img");
    image.src = `captures/${button.dataset.panel}.webp`;
    image.alt = button.querySelector("strong").textContent;
    if (!reducedMotion.matches) image.animate([{opacity: .4, transform: "translateY(5px)"}, {opacity: 1, transform: "none"}], {duration: 240, easing: "ease-out"});
    updateCaption();
  };
});
function updateCaption() {
  const panel = find('.options [aria-pressed="true"]').dataset.panel;
  const caption = find(".capture figcaption");
  if (panel === "process") caption.textContent = text("进程树模拟界面 · 含示例数据", "Simulated process tree · Sample data");
  else if (panel === "battery") caption.textContent = text("电池页局部 · 含示例数据", "Battery detail · Sample data");
  else caption.textContent = text("原生界面截图 · 含示例数据", "Native screenshots with sample data");
}
const chapters = [...all(".chapters button")];
function highlightChapter() {
  const active = chapters.findLast(button => Number(button.dataset.time) <= video.currentTime + .001);
  if (!active || active.hasAttribute("aria-current")) return;
  chapters.forEach(button => button.removeAttribute("aria-current"));
  active.setAttribute("aria-current", "true");
  const strip = active.parentElement;
  if (active.offsetLeft < strip.scrollLeft || active.offsetLeft + active.offsetWidth > strip.scrollLeft + strip.clientWidth) {
    strip.scrollTo({left: active.offsetLeft - (strip.clientWidth - active.offsetWidth) / 2, behavior: reducedMotion.matches ? "instant" : "smooth"});
  }
}
chapters.forEach(button => {
  button.onclick = () => {
    video.currentTime = Number(button.dataset.time);
    highlightChapter();
    video.play().catch(() => video.focus());
  };
});
video.addEventListener("timeupdate", highlightChapter);
find("#watch").onclick = () => {
  film.showModal();
  if (video.ended) video.currentTime = 0;
  highlightChapter();
  schedule();
  video.play().catch(() => video.focus());
};
all("[data-install]").forEach(button => {
  button.onclick = () => {
    install.showModal();
    schedule();
  };
});
all("dialog").forEach(dialog => {
  dialog.querySelector(".close").onclick = () => dialog.close();
  dialog.onclose = () => {
    if (dialog === film) video.pause();
    schedule();
  };
  dialog.onclick = event => {
    if (event.target !== dialog) return;
    const bounds = dialog.getBoundingClientRect();
    if (event.clientX < bounds.left || event.clientX > bounds.right ||
        event.clientY < bounds.top || event.clientY > bounds.bottom) dialog.close();
  };
});

all("[data-en]").forEach(element => element.dataset.zh = element.textContent);
all("[data-label]").forEach(element => element.dataset.zhLabel = element.getAttribute("aria-label"));
find("#language").onclick = () => {
  english = !english;
  document.documentElement.lang = english ? "en" : "zh-Hans";
  all("[data-en]").forEach(element => element.textContent = text(element.dataset.zh, element.dataset.en));
  all("[data-label]").forEach(element => label(element, element.dataset.zhLabel, element.dataset.label));
  find(".capture img").alt = find(".options [aria-pressed=true] strong").textContent;
  updateCaption();
  populateScenes();
  if (atlas) {
    buildHotspots();
    draw(current);
    updateControls();
  }
};
