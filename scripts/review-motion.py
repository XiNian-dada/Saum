#!/usr/bin/env python3
"""Run SaumBench window recordings and generate an offline, chaptered review.

python3 scripts/review-motion.py /path/to/new-directory
python3 scripts/review-motion.py /path/to/recordings --log /path/to/run.log

Requires macOS 15+, the benchmark build and Python with opencv-python.
"""
import argparse
from bisect import bisect_left
from collections import defaultdict
import json
from pathlib import Path
import re
import subprocess
import sys

import cv2

ROOT = Path(__file__).resolve().parents[1]
BENCH = ROOT / "dist/SaumBench.app/Contents/MacOS/Saum"
SECTIONS = {
    "island": "音乐、系统 HUD 与 USB", "handoff": "下载与耳机交接", "workspace": "日程、计时、镜子与暂存",
    "tabs": "六页切换与快速折返", "navigation": "进程与端口", "search": "设置定位",
    "welcome": "首次引导", "clipboard": "剪贴板", "cleaning": "清洁模式", "ocr": "文字识别",
    "countdown": "录制倒计时", "overflow": "顶栏扩展", "pin": "悬浮贴图",
}
EXTRA_SECTIONS = {
    "power": "接通电源、切回电池与快速反向",
    "dashboard": "概览与电量变化", "lyrics": "歌词推进与播放控制", "queue": "通知与设备交接",
    "settings-preview": "设置内的预览与开合", "permissions": "引导入场与权限反馈",
    "fly-in": "截图飞入与跟随指针", "mobile": "iPhone 与 iPad 接入、断开",
    "accessibility": "左侧常规动效，右侧减少动态效果",
    "layers": "诊断报告、内存回收与退出提示", "pointer": "悬停、展开与回弹",
    "shelf": "暂存架移除、拖入与下载召回", "clipboard-details": "剪贴板筛选与收藏",
    "toolbar": "截图标注与识别工具栏", "recording-hud": "录制状态与暂停恢复",
    "controls": "风扇编辑与启动项详情",
    "timer": "计时、保活预设与自然归零", "privacy": "隐私指示点变化",
}


def capture(folder):
    if folder.exists() and any(folder.iterdir()):
        raise SystemExit("Choose a new or empty output directory.")
    if not BENCH.exists():
        raise SystemExit("Build dist/SaumBench.app with ./scripts/build-app.sh --benchmark first.")
    command = [
        str(BENCH), "--ui-bench=motion_audit", f"--ui-bench-capture={folder}",
        "--ui-bench-mode=background",
    ]
    try:
        result = subprocess.run(
            command,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            timeout=900,
        )
    except subprocess.TimeoutExpired as error:
        output = error.stdout or ""
        if isinstance(output, bytes):
            output = output.decode(errors="replace")
        raise SystemExit("Motion recording timed out after 900 seconds.\n" + output)
    if not folder.is_dir():
        raise SystemExit(result.stdout)
    log = folder / "motion.log"
    log.write_text(result.stdout)
    if result.returncode:
        raise SystemExit(f"Recording failed (exit {result.returncode}). See {log}")
    return log


def decode(path, *, filled_from=None):
    video = cv2.VideoCapture(str(path))
    previous = None
    times, changes = [], []
    # These windows stay open for the whole clip. Losing the window can look
    # like a large, successful transition to a frame-difference check alone.
    persistent = path.stem in {"tabs", "navigation", "layers", "dashboard", "controls"}
    blank_at = None
    try:
        while True:
            ok, image = video.read()
            if not ok:
                break
            pts = video.get(cv2.CAP_PROP_POS_MSEC) / 1000
            times.append(pts)
            # Preserve small controls and color-only selection changes. Compare the actual
            # presentation timestamps because window recordings can have variable frame rates.
            sample = cv2.resize(image, (640, 360), interpolation=cv2.INTER_LINEAR)
            if persistent and blank_at is None and cv2.meanStdDev(sample)[1].max() < 2:
                blank_at = pts
            if filled_from is not None and pts >= filled_from and blank_at is None:
                # These panels fill the frame apart from rounded corners. A moving
                # window can expose the recording matte without going fully blank.
                # BGR range around motionCaptureMatteColor, allowing for H.264.
                matte = cv2.inRange(sample, (110, 90, 70), (134, 114, 94))
                if cv2.countNonZero(matte) > matte.size // 4:
                    blank_at = pts
            if previous is not None:
                difference = cv2.absdiff(previous, sample)
                if cv2.countNonZero(cv2.inRange(difference, (0, 0, 0), (10, 10, 10))) <= 640 * 360 - 16:
                    changes.append(pts)
            previous = sample
    finally:
        video.release()
    return times, changes, blank_at


def is_action(label):
    return ("check" not in label.split("-") and not label.startswith("verify-")
            and not label.endswith("-terminal") and label not in {"progress", "prepare"})


def analyze(folder, log):
    plan = re.search(r"^MOTION_PLAN previews=(.+)$", log, re.M)
    if not plan:
        raise ValueError("Missing preview manifest")
    expected = plan[1].split(",")
    events = defaultdict(list)
    for clip, label, time in re.findall(r"^MOTION_EVENT ([\w-]+) ([\w-]+) t=([\d.]+)", log, re.M):
        events[clip].append((label, float(time)))
    recordings = re.findall(r"^MOTION_SAVED ([\w-]+) ", log, re.M)
    saved = set(recordings)
    metrics_path = folder / "motion-metrics.json"
    if not metrics_path.exists():
        raise ValueError("Missing motion-metrics.json")
    try:
        metrics = json.loads(metrics_path.read_text())
    except (OSError, json.JSONDecodeError) as error:
        raise ValueError(f"Invalid motion-metrics.json: {error}") from error
    if metrics.get("schemaVersion") != 1 or metrics.get("mode") != "background":
        raise ValueError("motion-metrics.json must use schemaVersion=1 and background mode")
    if not isinstance(metrics.get("intervals"), list):
        raise ValueError("motion-metrics.json intervals must be an array")
    clips_metrics = metrics.get("clips")
    if not isinstance(clips_metrics, dict):
        raise ValueError("motion-metrics.json clips must be an object")
    if set(clips_metrics) != saved:
        raise ValueError("motion-metrics.json clips keys do not match MOTION_SAVED")
    for name, summary in clips_metrics.items():
        if not isinstance(summary, dict):
            raise ValueError(f"motion-metrics.json clip {name} must be an object")
        frame_count = summary.get("frameCount")
        intervals = summary.get("intervals")
        if isinstance(frame_count, bool) or not isinstance(frame_count, int) or frame_count <= 0:
            raise ValueError(f"motion-metrics.json clip {name} must have frameCount > 0")
        if not isinstance(intervals, list) or len(intervals) != frame_count - 1:
            raise ValueError(f"motion-metrics.json clip {name} has invalid intervals")
    plans = re.findall(r"^MOTION_STEPS ([\w-]+) labels=([\w,-]+)$", log, re.M)
    has_manifest = bool(plans or saved.intersection(EXTRA_SECTIONS))
    sections = SECTIONS | EXTRA_SECTIONS if has_manifest else SECTIONS
    errors = []
    if not re.search(r"^MOTION_END failures=0$", log, re.M) or "UI_BENCH_ASSERT_FAIL" in log:
        errors.append("Incomplete run or failed state assertions")
    if len(recordings) != len(saved) or len(expected) != len(set(expected)):
        errors.append("Duplicate clip or preview name")
    if set(events) != saved or not set(sections) <= saved:
        errors.append(f"Missing videos: {(set(events) | set(sections)) - saved}, missing events: {saved - set(events)}")
    if has_manifest and (len(plans) != len(saved) or {name for name, _ in plans} != saved):
        errors.append("Recording manifest does not match saved clips")
    for name, labels in plans:
        if labels.split(",") != [label for label, _ in events[name]]:
            errors.append(f"{name}: missing, repeated or out-of-order actions")
    clips, covered = [], []
    for name in dict.fromkeys([*sections, *events]):
        steps = events[name]
        if not steps:
            continue
        filled_from = None
        if name in {"clipboard", "clipboard-details", "accessibility"}:
            filled_from = 0
        elif name == "permissions":
            # The fixture starts empty, then mounts the welcome screen.
            filled_from = next((t for label, t in steps if label == "permissions"), None)
        times, changes, blank_at = decode(folder / (name + ".mp4"), filled_from=filled_from)
        if blank_at is not None:
            errors.append(f"{name}: window disappeared or was clipped at {blank_at:.3f}s")
        # ScreenCaptureKit can stop emitting frames before a final state assertion.
        actions = [(i, label, start) for i, (label, start) in enumerate(steps) if is_action(label)]
        if (not changes or not actions or times[-1] < actions[-1][2] - 0.12 or any(a > b for a, b in zip(times, times[1:]))
                or any(a[1] >= b[1] for a, b in zip(steps, steps[1:]))):
            errors.append(f"{name}: empty, frozen, invalid timestamps or truncated")
            continue
        chapters = []
        for j, (i, label, start) in enumerate(actions):
            end = actions[j + 1][2] if j + 1 < len(actions) else times[-1] + 0.001
            if name.startswith("preview-"):
                if label == "dismiss":
                    continue
                if label not in expected or [k for k, _ in steps[i+1:i+3]] != ["check", "dismiss"]:
                    errors.append(f"{name}: invalid sequence for {label}")
                    continue
                end = steps[i+2][1]
            count = bisect_left(changes, end) - bisect_left(changes, start)
            minimum = 3 if name.startswith("preview-") else 1
            if count < minimum and (plans or name.startswith("preview-")):
                errors.append(f"{name}: no visible transition for {label} at {start:.3f}s ({count} changes)")
            elif name.startswith("preview-"):
                covered.append(label)
            chapters.append({"name": label, "start": round(start, 3), "changes": count})
        clips.append({"name": name, "title": sections.get(name, "半岛预览 " + str(len(clips) - len(sections) + 1)),
                      "frames": len(times), "end": round(times[-1], 3), "chapters": chapters})
    if sorted(covered) != sorted(expected):
        errors.append(f"Missing or repeated previews. Missing {set(expected) - set(covered)}")
    actions = [chapter for clip in clips if not clip["name"].startswith("preview-") for chapter in clip["chapters"]]
    return {"expected": len(expected), "covered": len(set(covered)), "actions": len(actions),
            "visible": sum(chapter["changes"] > 0 for chapter in actions), "clips": clips, "errors": errors}


HTML = """<!doctype html><html lang="zh-Hans"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Saum · 动画回看</title>
<style>
*{box-sizing:border-box}body{margin:0;background:#101113;color:#f6f6f7;font:15px -apple-system,system-ui}
main{display:grid;grid-template-columns:270px 1fr;max-width:1560px;margin:auto}nav,section{padding:22px}
nav{background:#191a1d;overflow:auto;height:100vh}h1{font-size:20px;margin:0 0 5px}h2{font-size:19px}
p,small{color:#acafb5}button,select{font:inherit;color:inherit;background:#27292d;padding:9px 12px;border:0;border-radius:6px;cursor:pointer}
button:hover,button.active,#chapters button.active{background:#375c8f}nav button{width:100%;text-align:left;margin:2px 0;background:none}
video{width:100%;height:60vh;display:block;background:#090a0b;object-fit:contain}
header,#chapters,footer{display:flex;flex-wrap:wrap;align-items:center;gap:7px}header{justify-content:space-between}
footer{margin:14px 0}#chapters button{font-size:14px}small{font-variant-numeric:tabular-nums}
@media(max-width:760px){main{display:flex;flex-direction:column-reverse}nav{height:auto}video{height:40vh}}
</style><main><nav><h1>Saum · 动画回看</h1><p id="summary"></p></nav><section>
<header><h2></h2><select aria-label="播放速度"><option>1×</option><option>0.5×</option><option>0.25×</option></select></header>
<video controls muted playsinline></video>
<footer><button id="prev">上一段</button><button id="next">下一段</button>
<label><input type="checkbox" checked> 连播</label><small></small></footer><div id="chapters"></div></section></main>
<script>
const report=REPORT, clips=report.clips, q=s=>document.querySelector(s), video=q('video')
let index=0
q('#summary').textContent='半岛预览 '+report.covered+' / '+report.expected+' · 交互画面变化 '+report.visible+' / '+report.actions+' · '+clips.length+' 段录像'
function button(parent,title,action){
  const b=document.createElement('button')
  b.textContent=title
  b.onclick=action
  q(parent).append(b)
}
function rate(){video.playbackRate=parseFloat(q('select').value)}
function openClip(i,play=true){
  index=i
  const clip=clips[i]
  q('h2').textContent=clip.title
  document.querySelectorAll('nav button').forEach((b,j)=>b.classList.toggle('active',j===i))
  video.src=clip.name+'.mp4'
  rate()
  q('#chapters').replaceChildren()
  clip.chapters.forEach(c=>button('#chapters',c.start.toFixed(2)+'  '+c.name,()=>{
    video.currentTime=Math.max(0,c.start-0.16)
    video.play()
  }))
  if(play)video.play()
}
clips.forEach((c,i)=>button('nav',c.title,()=>openClip(i)))
q('select').onchange=rate
q('#prev').onclick=()=>openClip((index+clips.length-1)%clips.length)
q('#next').onclick=()=>openClip((index+1)%clips.length)
video.onloadedmetadata=rate
video.ontimeupdate=()=>{
  const clip=clips[index]
  q('small').textContent=video.currentTime.toFixed(3)+' s · '+clip.frames+' 帧'
  const active=clip.chapters.findLastIndex(c=>c.start<=video.currentTime)
  document.querySelectorAll('#chapters button').forEach((b,j)=>b.classList.toggle('active',j===active))
}
video.onended=()=>{if(q('input').checked&&index+1<clips.length)openClip(index+1)}
openClip(0,false)
</script></html>"""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--log", type=Path, help="Review existing recordings without starting the app")
    args = parser.parse_args()
    folder = args.directory.resolve()
    log = args.log or capture(folder)
    report = analyze(folder, log.read_text())
    (folder / "coverage.json").write_text(json.dumps(report, ensure_ascii=False, indent=2))
    print(f"{report['covered']}/{report['expected']} previews, {len(report['clips'])} clips, "
          f"{sum(c['frames'] for c in report['clips'])} frames")
    if report["errors"]:
        sys.exit("\n".join(report["errors"]))
    (folder / "index.html").write_text(HTML.replace("REPORT", json.dumps(report)))
    print(folder / "index.html")


if __name__ == "__main__":
    main()
