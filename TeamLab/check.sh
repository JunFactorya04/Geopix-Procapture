#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
swiftc -frontend -parse GeopixProCapture/Team/*.swift GeopixProCapture/App/RootView.swift GeopixProCapture/Views/Device/{NetworkViews,ConnectView}.swift
swiftc GeopixProCapture/Team/TeamCore.swift TeamLab/Run.swift -o "$d/TeamTest"
"$d/TeamTest"
cp TeamLab/{station,association}.py "$d/"
python3 - "$d" <<'PY'
import plistlib,sys,pathlib,json,subprocess
d=pathlib.Path(sys.argv[1])
e=plistlib.loads(pathlib.Path("Config/GeopixProCapture.entitlements").read_bytes())
i=plistlib.loads(pathlib.Path("Config/Info.plist").read_bytes())
assert "applinks:geopix.tw" in e["com.apple.developer.associated-domains"]
assert i["CFBundleURLTypes"][0]["CFBundleURLSchemes"] == ["geopix"]
assert e["com.apple.developer.networking.HotspotConfiguration"] and i["NSCameraUsageDescription"] and i["NSLocalNetworkUsageDescription"]
e['application-identifier']="TESTONLY01.tw.geopix.procapture"
(d/'fixture.plist').write_bytes(plistlib.dumps(e))
subprocess.run([sys.executable,'association.py','fixture.plist'],cwd=d,check=True)
a=json.loads((d/'web/.well-known/apple-app-site-association').read_text())
assert a['applinks']['details'][0]['appIDs']==[e['application-identifier']]
assert a["applinks"]["details"][0]["components"] == [{"/":"/invite/"}]
subprocess.run([sys.executable,'station.py','--test-key'],cwd=d,check=True)
s=(d/'station-private.rsc').read_text()
assert s.count('/interface bridge vlan add')==6 and s.count('dhcp-server add')==6 and 'GPX-TEST' in s
assert 'GPX-DENY' in s and 'rest-api' in s
print("PASS AASA fixture, plist, URL scheme, six-zone station template")
PY
node TeamLab/test-web.js
