#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
python3 tools/protocol_vectors.py --check
plutil -lint WaterClient/Info.plist WaterClient.xcodeproj/project.pbxproj
DEVICE_ID=$(xcrun simctl list devices available --json | python3 -c '
import json,re,sys
data=json.load(sys.stdin)
phones=[]
for runtime,devices in data["devices"].items():
    version=re.search(r"iOS-(\d+)-(\d+)", runtime)
    if not version or int(version[1])<16: continue
    for device in devices:
        if "iPhone" in device["name"] and device.get("isAvailable",True):
            phones.append((tuple(map(int,version.groups())),device))
if not phones: raise SystemExit("No available iPhone simulator")
print(sorted(phones,key=lambda row: row[0],reverse=True)[0][1]["udid"])
')
WATER_TEST_RESULTS="build/WaterClientTests-$(date +%Y%m%d-%H%M%S)-$$.xcresult"
xcodebuild test \
  -project WaterClient.xcodeproj \
  -scheme WaterClient \
  -destination "platform=iOS Simulator,id=$DEVICE_ID" \
  -derivedDataPath build/DerivedData \
  -resultBundlePath "$WATER_TEST_RESULTS" \
  -parallel-testing-enabled NO \
  SWIFT_VERSION=5.0 \
  SWIFT_STRICT_CONCURRENCY=minimal
xcrun xcresulttool get test-results summary --path "$WATER_TEST_RESULTS" > build/test-summary.json
python3 -c '
import json,re
from pathlib import Path
with open("build/test-summary.json") as stream: summary=json.load(stream)
expected=sum(len(re.findall(r"\bfunc\s+test\w+\s*\(", path.read_text())) for path in Path("WaterClientTests").glob("*.swift"))
assert expected > 0
assert summary["passedTests"] == expected, summary
assert summary["failedTests"] == 0, summary
assert summary["skippedTests"] == 0, summary
print(f"Verified all {expected} XCTest cases passed")
'
