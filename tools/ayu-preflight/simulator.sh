#!/bin/bash
# Run all isolated tests on an available iPhone Simulator. No app or profiles.
set -euo pipefail
work=$(mktemp -d)
pkg="$work/AyuPreflight"
python3 tools/ayu-preflight/archive/stage.py "$pkg" --simulator
bash tools/ayu-preflight/isolated.sh "$pkg"
bash tools/ayu-preflight/filters.sh "$pkg"
cd "$pkg"
xcrun simctl list runtimes
device=$(python3 - <<'PY'
import json, subprocess, sys
devices = json.loads(subprocess.check_output(["xcrun","simctl","list","devices","available","-j"]))["devices"]
sdk = subprocess.check_output(["xcrun","--sdk","iphonesimulator","--show-sdk-version"],text=True).strip()
runtimes = json.loads(subprocess.check_output(["xcrun","simctl","list","runtimes","-j"]))["runtimes"]
versions = {r["identifier"]: r["version"] for r in runtimes if r["name"].startswith("iOS ") and r["isAvailable"]}
phones = [(versions[key] == sdk, d["name"] == "iPhone 17", tuple(map(int,versions[key].split("."))), d["name"], d["udid"])
          for key, group in devices.items() if key in versions for d in group if d["name"].startswith("iPhone")]
if not phones:
    sys.exit("No available iPhone Simulator")
_, _, version, name, udid = max(phones)
print("Simulator runtime:", name, "iOS", ".".join(map(str,version)), file=sys.stderr)
print(udid)
PY
)
xcodebuild -list -json > "$work/schemes.json"
scheme=$(python3 - "$work/schemes.json" <<'PY'
import json,sys
found = [s for node in json.load(open(sys.argv[1])).values() for s in node.get("schemes", [])]
print("Available schemes:",found,file=sys.stderr)
print(next(s for s in ("AyuPreflight-Package", "AyuPreflight") if s in found))
PY
)
xcodebuild test -scheme "$scheme" -destination "platform=iOS Simulator,id=$device" \
    -parallel-testing-enabled NO -maximum-concurrent-test-simulator-destinations 1 \
    -derivedDataPath "$work/Build" -resultBundlePath "$work/Checks.xcresult" \
    -jobs 2
xcrun xcresulttool get test-results summary --path "$work/Checks.xcresult" > "$work/results.json"
python3 - "$work/results.json" <<'PY'
import json, re, sys
from pathlib import Path
expected = sum(len(re.findall(r"^\s*func test\w+\(", f.read_text(), re.M)) for f in Path("Tests").rglob("*.swift"))
result = json.load(open(sys.argv[1]))
print("Simulator checks:", result["passedTests"], "passed of", expected)
assert expected >= 245 and result["passedTests"] == expected and result["failedTests"] == 0
PY
