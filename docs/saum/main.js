"use strict";

const find = selector => document.querySelector(selector);
const all = selector => document.querySelectorAll(selector);
const notch = find(".notch");
const fold = find("#fold");
const toggle = find("#toggle");
const position = find("#position");
const gallery = find("#gallery");
const install = find("#install");
const reducedMotion = matchMedia("(prefers-reduced-motion: reduce)");
let english = false;
let visible = false;
let playing = !reducedMotion.matches;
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

const tracks = [
  ["Afterglow", "The Slow Hours", 224, 0],
  ["Tidal Blue", "East Cape", 192, 214],
  ["Hinterland", "June & Iris", 267, 90],
];
let track = 0;

function formatTime(seconds) {
  return `${Math.floor(seconds / 60)}:${String(seconds % 60).padStart(2, "0")}`;
}

function updateProgress() {
  const seconds = position.valueAsNumber;
  find("#elapsed").textContent = formatTime(seconds);
  find("#remaining").textContent = `−${formatTime(position.max - seconds)}`;
  position.style.setProperty("--filled", `${100 * seconds / position.max}%`);
  position.setAttribute("aria-valuetext", `${formatTime(seconds)} / ${formatTime(position.max)}`);
}

function changeTrack(direction) {
  track = (track + direction + tracks.length) % tracks.length;
  const [title, artist, duration, hue] = tracks[track];
  find("#title").textContent = title;
  find("#artist").textContent = artist;
  find(".cover").style.filter = `hue-rotate(${hue}deg)`;
  position.max = duration;
  position.value = 0;
  updateProgress();
}

function updatePlayback() {
  notch.classList.toggle("paused", !playing);
  icon(toggle, playing ? "pause" : "play");
  label(toggle, playing ? "暂停" : "播放", playing ? "Pause" : "Play");
  schedule();
}

find("#prev").onclick = () => changeTrack(-1);
find("#skip").onclick = () => changeTrack(1);
position.oninput = updateProgress;
toggle.onclick = () => {
  playing = !playing;
  updatePlayback();
};
reducedMotion.onchange = () => {
  if (reducedMotion.matches) {
    playing = false;
    updatePlayback();
  }
};

const progress = find("progress");
function setDownload(value) {
  progress.value = value;
  icon(find("#download-panel .track > svg"), value === 100 ? "check" : "download");
  find("#download-panel").style.setProperty("--accent", value === 100 ? "#6dea9b" : "#7bbcff");
  find("#transfer").textContent = value === 100
    ? text("下载完成 · 160 MB", "Complete · 160 MB")
    : `${value}%　·　16 MB/s`;
}
find("#restart").onclick = () => {
  setDownload(0);
  schedule();
};

function schedule() {
  clearInterval(timer);
  const inactive = !visible || document.hidden || gallery.open || install.open || notch.classList.contains("folded");
  notch.classList.toggle("offscreen", inactive);
  if (inactive) return;
  if (notch.dataset.scene === "music" && playing) {
    timer = setInterval(() => {
      if (position.valueAsNumber >= Number(position.max)) changeTrack(1);
      else {
        position.stepUp();
        updateProgress();
      }
    }, 1000);
  }
  if (notch.dataset.scene === "download" && progress.value < 100) {
    timer = setInterval(() => {
      setDownload(Math.min(100, progress.value + 5));
      if (progress.value === 100) clearInterval(timer);
    }, 500);
  }
}
new IntersectionObserver(([entry]) => {
  visible = entry.isIntersecting;
  schedule();
}).observe(notch);
document.addEventListener("visibilitychange", schedule);

const events = [
  ["设计评审", "Design review", "10:00 – 10:30"],
  ["项目周会", "Weekly sync", "09:30 – 10:00"],
  ["咖啡小聚", "Coffee break", "14:00 – 14:30"],
  ["产品演示", "Product demo", "13:30 – 14:30"],
  ["团队分享", "Team talk", "16:00 – 17:00"],
  ["山间徒步", "Alpine hike", "08:00 – 12:00"],
  ["音乐会", "Concert", "19:00 – 21:00"],
];
let selectedDay = 0;
function chooseDay(index) {
  selectedDay = index;
  all("#week button").forEach((button, day) => button.setAttribute("aria-pressed", day === index));
  const [chinese, translation, time] = events[index];
  find(".appointment strong").textContent = text(chinese, translation);
  find(".appointment small").textContent = time;
}
function renderWeek() {
  const week = find("#week");
  week.replaceChildren();
  events.forEach((event, index) => {
    const button = document.createElement("button");
    const day = document.createElement("small");
    day.textContent = text("一二三四五六日", "MTWTFSS")[index];
    button.append(day, index + 9);
    button.onclick = () => chooseDay(index);
    week.append(button);
  });
  chooseDay(selectedDay);
}

function expand(open) {
  notch.classList.toggle("folded", !open);
  fold.setAttribute("aria-expanded", open);
  label(fold, open ? "收起灵动半岛" : "展开灵动半岛", open ? "Collapse Notch Island" : "Expand Notch Island");
  schedule();
}
fold.onclick = () => expand(notch.classList.contains("folded"));
all(".scenes button").forEach(button => {
  button.onclick = () => {
    const scene = button.dataset.scene;
    notch.dataset.scene = scene;
    icon(fold, scene);
    all(".scenes button").forEach(item => item.setAttribute("aria-pressed", item === button));
    all("#panels > div").forEach(panel => panel.hidden = panel.id !== `${scene}-panel`);
    if (scene === "download") setDownload(25);
    expand(true);
  };
});

all(".options button").forEach(button => {
  button.onclick = () => {
    all(".options button").forEach(item => item.setAttribute("aria-pressed", item === button));
    all(".mock").forEach(mock => mock.hidden = mock.id !== button.dataset.feature);
  };
});
find("#more").onclick = () => {
  const extra = find(".extra");
  extra.hidden = !extra.hidden;
  find("#more").setAttribute("aria-expanded", !extra.hidden);
};
find("#limit").oninput = event => find("output").value = `${event.target.value}%`;

const clips = [
  ["workspace", "日程与专注", "Calendar & focus"],
  ["now-playing", "音乐与歌词", "Music & lyrics"],
  ["airpods-3d", "AirPods 开盖", "AirPods pairing"],
  ["downloads", "下载进度", "Downloads"],
  ["privacy-drop", "隐私提示与文件暂存", "Privacy & Drop Shelf"],
  ["usb-display", "USB 与外接显示器", "USB & displays"],
];
let clip = 0;
function showClip(direction) {
  clip = (clip + direction + clips.length) % clips.length;
  const [file, chinese, translation] = clips[clip];
  const image = find(".footage img");
  image.alt = text(chinese, translation);
  image.src = `../assets/notch-${file}.gif`;
  find(".pager span").textContent = `${image.alt}　${clip + 1} / ${clips.length}`;
}
find(".pager button:first-child").onclick = () => showClip(-1);
find(".pager button:last-child").onclick = () => showClip(1);
gallery.onkeydown = event => {
  if (event.key === "ArrowLeft") showClip(-1);
  if (event.key === "ArrowRight") showClip(1);
};
find("#watch").onclick = () => {
  showClip(0);
  gallery.showModal();
  schedule();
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
    if (dialog === gallery) find(".footage img").removeAttribute("src");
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
  expand(!notch.classList.contains("folded"));
  updatePlayback();
  renderWeek();
  setDownload(progress.value);
};
renderWeek();
updatePlayback();
updateProgress();
