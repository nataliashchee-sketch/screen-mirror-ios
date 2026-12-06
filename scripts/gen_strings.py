"""Builds Localizable.strings and InfoPlist.strings for every language.

Localization/keys.json      - English source strings, in order
Localization/<lang>.txt     - one translation per line, same order
Localization/<lang>.info.txt - 6 lines: local network, photos, camera,
                               microphone, location, extension local network
Run: python3 scripts/gen_strings.py
"""
import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LOC = os.path.join(ROOT, "Localization")
INFO_KEYS = ["NSLocalNetworkUsageDescription", "NSPhotoLibraryUsageDescription", "NSCameraUsageDescription",
             "NSMicrophoneUsageDescription", "NSLocationWhenInUseUsageDescription"]


def esc(text):
    return text.replace("\\", "\\\\").replace('"', '\\"')


def write(path, pairs):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        for key, value in pairs:
            f.write(f'"{esc(key)}" = "{esc(value)}";\n')


def main():
    keys = json.load(open(os.path.join(LOC, "keys.json"), encoding="utf-8"))
    languages = sorted(f[:-4] for f in os.listdir(LOC) if f.endswith(".txt") and not f.endswith(".info.txt"))
    ok = True
    for lang in languages:
        lines = open(os.path.join(LOC, f"{lang}.txt"), encoding="utf-8").read().rstrip("\n").split("\n")
        if len(lines) != len(keys):
            print(f"{lang}: {len(lines)} lines, expected {len(keys)}")
            ok = False
            continue
        for key, value in zip(keys, lines):
            if key.count("%@") != value.count("%@") or key.count("%lld") != value.count("%lld"):
                print(f"{lang}: placeholder mismatch: {key!r} -> {value!r}")
                ok = False
        pairs = list(zip(keys, lines))
        for target in ["ScreenMirror/Resources", "BroadcastExtension", "Widgets"]:
            write(os.path.join(ROOT, target, f"{lang}.lproj", "Localizable.strings"), pairs)
        info_path = os.path.join(LOC, f"{lang}.info.txt")
        if os.path.exists(info_path):
            info = open(info_path, encoding="utf-8").read().rstrip("\n").split("\n")
            write(os.path.join(ROOT, "ScreenMirror/Resources", f"{lang}.lproj", "InfoPlist.strings"),
                  [("CFBundleDisplayName", "Screen Mirror")] + list(zip(INFO_KEYS, info[:5])))
            write(os.path.join(ROOT, "BroadcastExtension", f"{lang}.lproj", "InfoPlist.strings"),
                  [("NSLocalNetworkUsageDescription", info[5])])
    print("languages:", ", ".join(languages))
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
