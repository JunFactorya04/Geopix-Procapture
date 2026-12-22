# Geopix Pro Capture (iOS)

**Media V3** (card browsing over WiFi and USB): [hand-off and tests](docs/AI_HANDOFF_MEDIA_V3_VI.md) ·
[real-camera checklist](docs/MEDIA_CHECKLIST.md) · [third-party code](ThirdParty/README.md)

Native SwiftUI app for the Geopix box (ESP32). It replaces the box's web page: the phone joins the
box's own WiFi (`GEOPIX-<label>`) and talks to it directly over `ws://192.168.4.1/ws` with
Network.framework. No WebView, no local server.

The protocol and screens follow `docs/IOS_HANDOFF.md`.

## Open and run

1. Install Xcode 26 (this project targets iOS 17+, built with the iOS 26 SDK; Xcode 26.x runs on Intel Macs).
2. Open `GeopixProCapture.xcodeproj`, pick your Team under Signing & Capabilities, run on an iPhone.
3. No box nearby? Tap **Try the demo box** on the first screen (or add `-demo` to the scheme's launch
   arguments). The demo box simulates hub A plus members B and C.

## Tabs

| Tab | What it does |
|---|---|
| Dashboard | Status at a glance: mode on the box, battery, links, sensor, linked boxes, Start/Stop |
| Control | Every mode (Auto Shoot, Trail, Multi Box, Timelapse, Trigger, Sleep & Wake, Setting, Update) with settings drawn from the box's schema |
| Live View | Camera live view with manual focus (focus ring, near/far steps, A/B marks, peaking, magnify), exposure and shutter. Runs on a demo lens until a camera link is added (`CameraTransport`). |
| Device | Box details, user guide, firmware links |

## Layout

```
GeopixProCapture/
  App/          app entry, tabs, navigation
  Link/         WebSocket link, BoxStore (protocol rules), demo box, WiFi join, firmware update
  Model/        JSON helpers, schema, box state, camera model, demo data
  Views/        Dashboard, Modes (Control), LiveView, Device, Common components
Config/         Info.plist (Local Network, Bonjour, camera, ATS) and entitlements (Hotspot)
.github/        CI: builds on macOS 26 with Xcode 26 and screenshots every screen in the demo box
```

## Protocol rules kept from the web app

`hi` → `snap` → `tsync`; ping every 4 s; reconnect after 10 s of silence with 1–8 s backoff; `set` is
pessimistic with a 2 s ack timeout; frames ≤ 200 bytes; Stop needs two taps; member frames (`#…`)
are reassembled; firmware upload only from the main menu.
