"""Builds the web version of the app into build/web - the same
lib/main.dart as the phone, with the phone-only tools hidden (kIsWeb).

Plain Python so the same command works on Windows and macOS (devdash's
"Deploy frontend" workflow runs it, then `firebase deploy --only hosting`).

Every asset stays: the web build has the gym videos, Bible and Harpa too.
The browser only fetches an asset when a screen asks for it, so they cost
nothing at startup.
"""
import shutil
import subprocess
import sys
import time
from pathlib import Path

root = Path(__file__).resolve().parent.parent
out = root / "build" / "web"

# On Windows flutter is flutter.bat, which subprocess only finds via which().
flutter = shutil.which("flutter")
if flutter is None:
    sys.exit("flutter not found on PATH")

# Shown on the "Mais" tab as when the site was published (this script runs
# right before `firebase deploy`); lib/utils/build_info.dart formats it in GMT-3.
build_time = int(time.time() * 1000)
code = subprocess.call([flutter, "build", "web", "--release",
                        f"--dart-define=BUILD_TIME={build_time}"], cwd=root)
if code != 0:
    sys.exit(code)

# The database runs in memory on the main thread (LocalDb), so sqflite's
# shared-worker script is never loaded.
(out / "sqflite_sw.js").unlink(missing_ok=True)

size = sum(f.stat().st_size for f in out.rglob("*") if f.is_file())
print(f"build/web: {size / 1024 / 1024:.1f} MB")
