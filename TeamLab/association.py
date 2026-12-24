"""Generate AASA from a signed .app, an exported entitlements plist or a verified App ID prefix."""
import sys, json, re, pathlib, plistlib, subprocess
source=sys.argv[1]
bundle="tw.geopix.procapture"
if re.fullmatch("[A-Z0-9]{10}", source):
    appid=source+"."+bundle
else:
    data=(subprocess.check_output(["codesign","-d","--entitlements",":-",source])
          if source.endswith(".app") else pathlib.Path(source).read_bytes())
    e=plistlib.loads(data)
    if "applinks:geopix.tw" not in e.get("com.apple.developer.associated-domains",[]): sys.exit("Missing Associated Domains")
    appid=e["application-identifier"]
if not re.fullmatch("[A-Z0-9]{10}\\."+re.escape(bundle),appid): sys.exit("Wrong app identity")
target=pathlib.Path(__file__).resolve().parent/"web/.well-known/apple-app-site-association"
target.parent.mkdir(exist_ok=True,parents=True)
target.write_text(json.dumps({"applinks":{"details":[{"appIDs":[appid],"components":[{"/":"/invite/"}]}]}},indent=2))
print(target)
