"""Boots a simulator and runs ScreenshotTests in English, Ukrainian and Russian.
Usage: take_screenshots.py <iphone|ipad> <simulator udid>
PNGs land in appstore/screenshots/<lang>/<prefix>-<n>.png."""
import os
import struct
import subprocess
import sys
import time

prefix, udid = sys.argv[1], sys.argv[2]
out = os.path.abspath("appstore/screenshots")
os.makedirs(out, exist_ok=True)


def run(cmd, timeout, log=None):
    print(time.strftime("%H:%M:%S"), " ".join(cmd[:4]), "...", flush=True)
    try:
        with open(log or os.devnull, "w") as f:
            return subprocess.run(cmd, stdout=f, stderr=subprocess.STDOUT, timeout=timeout).returncode
    except subprocess.TimeoutExpired:
        print(f"  timed out after {timeout} s", flush=True)
        return -1


run(["xcrun", "simctl", "boot", udid], 300)
run(["xcrun", "simctl", "bootstatus", udid, "-b"], 600)
run(["xcrun", "simctl", "status_bar", udid, "override", "--time", "9:41", "--batteryState", "charged",
     "--batteryLevel", "100", "--wifiBars", "3", "--cellularBars", "4"], 60)

for lang in ["en", "uk", "ru"]:
    env = dict(os.environ, TEST_RUNNER_SCREENSHOT_DIR=out, TEST_RUNNER_SCREENSHOT_LANG=lang,
               TEST_RUNNER_SCREENSHOT_PREFIX=prefix)
    log = f"test-{prefix}-{lang}.log"
    cmd = ["xcodebuild", "test-without-building", "-project", "ScreenMirror.xcodeproj", "-scheme", "ScreenMirror",
           "-destination", f"id={udid}", "-derivedDataPath", "DD",
           "-only-testing:ScreenMirrorUITests/ScreenshotTests", "CODE_SIGNING_ALLOWED=NO"]
    print(time.strftime("%H:%M:%S"), prefix, lang, flush=True)
    try:
        subprocess.run(cmd, env=env, stdout=open(log, "w"), stderr=subprocess.STDOUT, timeout=600)
    except subprocess.TimeoutExpired:
        print("  timed out after 600 s", flush=True)
    for line in open(log, errors="ignore"):
        if "error:" in line or "passed" in line or "failed" in line or "skipped" in line.lower():
            print("  " + line.strip()[:300], flush=True)
    folder = os.path.join(out, lang)
    for name in sorted(os.listdir(folder)) if os.path.isdir(folder) else []:
        if name.startswith(prefix):
            w, h = struct.unpack(">II", open(os.path.join(folder, name), "rb").read()[16:24])
            print(f"  {lang}/{name} {w}x{h}", flush=True)
