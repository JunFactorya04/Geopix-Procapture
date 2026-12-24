# BLE + router link: firmware handoff (v1)

> **Tóm tắt (VI):** File này để mở trong project firmware ở VS Code. Box (M5 DinMeter / StampS3, ESP32-S3) thêm 3 thứ:
> (1) dịch vụ BLE NimBLE cho app iPhone, chạy song song với BLE tới máy ảnh;
> (2) WiFi STA nối vào router + mDNS để app tìm box trong mạng nội bộ;
> (3) giữ SoftAP + WebSocket hiện có làm dự phòng.
> Cả ba đường dùng **cùng một giao thức JSON** như WebSocket hiện tại (IOS_HANDOFF.md §3), nên phần xử lý lệnh trong firmware chỉ cần một hàm chung.

This document is the contract between the iOS app (`JunFactorya04/Geopix-Procapture`, `GeopixProCapture/Link/`) and the box firmware. The app side is already written against it. When the firmware and this file disagree, change one of them and keep this file true.

## 1. Transports and who picks what

| Transport | Box role | When the app uses it |
|---|---|---|
| **LAN (router)** | WiFi STA on the user's router, WebSocket `ws://<host>/ws` on port 80, mDNS | Preferred whenever found: fast, phone keeps internet, range = router coverage |
| **BLE** | NimBLE peripheral, GATT service below | Always kept when in range (≈10–30 m). Carries the link in the background (Live Activity / Dynamic Island) and when no WiFi path exists. Used to provision router credentials |
| **SoftAP** | Existing `GEOPIX-<label>` AP at `192.168.4.1`, `ws://192.168.4.1/ws` | Fallback in the field without a router, and for firmware upload when LAN is not set up |

The app sends commands on **one active transport** at a time: LAN > SoftAP > BLE. It keeps BLE connected in the background regardless, so the firmware must accept the same client on two transports at once and answer each transport on itself (reply on the transport the request came from; broadcast `st`/`cfg` on every connected transport).

## 2. One message handler for all transports

All three carry the existing text frames unchanged: `hi`, `snap`, `tsync`, `ping`/`pong`, `set`/`ack`/`err`, `act`, `cfg`, `st`, `bl`, and member chunks `#slot|id|idx|cnt|text`. Refactor the WebSocket handler into:

```cpp
enum class Via : uint8_t { WS, BLE };
void handleFrame(const char* text, size_t len, Via via, uint16_t client); // existing logic
void sendFrame(const char* text, size_t len, Via via, uint16_t client);    // WS or BLE notify
void broadcast(const char* text, size_t len);                              // all WS clients + all subscribed BLE centrals
```

### New / changed frames

| Frame | Direction | Meaning |
|---|---|---|
| `snap.sc` | box → app | Schema id: CRC32 (8 hex) of the `sections` JSON, computed once at boot. Not `ui` (that is the ETag of the embedded HTML and does not change when only the schema changes) |
| `{"t":"hi","k":"<sc>"}` | app → box | `k` = the schema id the app has cached. If it equals the box's current `sc`, the `snap` reply **omits `sections`** (saves ~6 KB over BLE). Without `k`, behave as today |
| `snap.dev.ip` | box → app | Box IP on the router, `""` when STA is not connected |
| `snap.dev.sta` | box → app | STA state: `0` off, `1` connecting, `2` connected, `3` wrong password, `4` SSID not found. Send it only once the box can join a router: without this key the app shows "Coming later" and no Set up button |
| `snap.dev.host` | box → app | mDNS host name without `.local`, e.g. `geopix-a` |
| `{"t":"name","n":"TNA-01"}` | app → box | Set the box name (§10); `""` removes it. Reply ack or err with `k` = `name` |
| `{"t":"net","s":"<ssid>","p":"<password>"}` | app → box, **BLE only** | Save router credentials (NVS) and connect STA. Reply `{"t":"ack","k":"net"}` at once, then broadcast `st` with the new `sta` state, and `{"t":"cfg","k":"sta","v":2}` when connected. Refuse on WebSocket with `{"t":"err","k":"net","msg":"Use Bluetooth"}` |
| `{"t":"act","k":"net.forget"}` | app → box | Erase router credentials, STA off |
| `{"t":"act","k":"ap","v":1}` / `v:0` | app → box | SoftAP on/off (for firmware upload when no router). Ack as usual. Not handled up to v2.5: the app asks the user to turn it on in CONNECT › Phone Link |

Frame size: keep **app → box ≤ 180 bytes** on BLE (app enforces it); box → app frames may be any length (chunked, §3.3). SSID ≤ 32 and password ≤ 63 bytes fit in one frame.

## 3. BLE (NimBLE)

### 3.1 Stack setup (ESP32-S3)

- Use **NimBLE** (NimBLE-Arduino `h2zero/NimBLE-Arduino@^1.4.3` on Arduino core 2.0.x / `espressif32@6.3.1`, the 2.x line needs Arduino core 3; or the ESP-IDF `nimble` host). Do not use Bluedroid: StampS3 has no PSRAM and needs the RAM for WiFi + web.
- Enable both roles so the existing camera link (central → Sony camera) keeps working:
  - `CONFIG_BT_NIMBLE_ROLE_CENTRAL=y`, `CONFIG_BT_NIMBLE_ROLE_PERIPHERAL=y`, `CONFIG_BT_NIMBLE_ROLE_OBSERVER=y`, `CONFIG_BT_NIMBLE_ROLE_BROADCASTER=y`
  - `CONFIG_BT_NIMBLE_MAX_CONNECTIONS=3` (camera + up to 2 phones)
  - `CONFIG_ESP_COEX_SW_COEXIST_ENABLE=y` (WiFi + BLE)
  - NimBLE-Arduino: set the same through `build_flags` (`-D CONFIG_BT_NIMBLE_MAX_CONNECTIONS=3`, etc.).
- `NimBLEDevice::init("GEOPIX-" + label)`; `NimBLEDevice::setMTU(247)` (iOS settles on 185).
- The camera link and the phone link must be independent. Today the box seems to pick one BLE target (`st.ble`: OFF / SONY / PHONE). The phone service must run whatever `st.ble` is.

### 3.2 GATT

Service UUID **`6E7A0001-6765-6F70-6978-000000000000`** (Geopix). All characteristics require an **encrypted, bonded** link.

| Characteristic | UUID | Properties | Content |
|---|---|---|---|
| RX | `6E7A0002-6765-6F70-6978-000000000000` | Write, Write Without Response (encrypted) | One complete text frame per write, UTF-8, ≤ 180 bytes, no header |
| TX | `6E7A0003-6765-6F70-6978-000000000000` | Notify (encrypted) | Box → app frames, chunked (§3.3) |
| Info | `6E7A0004-6765-6F70-6978-000000000000` | Read (encrypted) | `{"name":"Geopix A","label":"A","fw":"2.3","proto":1}` |

NimBLE-Arduino flags: `NIMBLE_PROPERTY::WRITE | WRITE_NR | WRITE_ENC` for RX, `NOTIFY | READ_ENC` for TX (notify on an encrypted link), `READ | READ_ENC` for Info.

### 3.3 Chunking box → app

Each TX notification = **1 header byte + payload**, payload ≤ (MTU − 3 − 1) bytes (per client: `pServer->getPeerMTU(connHandle)` in 1.4.x, `connInfo.getMTU()` in 2.x):

- header `0x01` = more pieces follow, `0x00` = last (or only) piece.
- The app appends payloads until a `0x00` piece, then handles the joined text as one frame.
- Send the pieces of one frame back to back; do not interleave two frames on the same connection.
- Use `notify()` and check the return; if the TX buffer is full (`BLE_HS_ENOMEM`), retry the same piece after ~10 ms.

### 3.4 Rates

- `st` over BLE: **1 per second while a job runs**, otherwise only on change (mode, run/stop, shots, battery step of 5 %, sensor detect). WebSocket keeps its current rate.
- `pong` for every `ping` (the app pings every 4 s and treats 10 s of silence as a dead link).
- While the shutter fires or a bulb opens/closes, hold BLE `st` for up to 300 ms so the camera link gets the air time.
- During a burst or continuous shooting (shutter held), send BLE `st` at most every 2 s and only after a shot's press/release has gone out; the camera link always goes first. Shutter commands themselves are a few bytes (press, release), so even 10 shots/s is far below what one link carries.

### 3.5 Connection parameters

- Phone link: after connect, request interval **30–50 ms**, latency 0, supervision timeout 4 s (`updateConnParams(handle, 24, 40, 0, 400)`). This is within Apple's accessory guidelines.
- Camera link: keep its current short interval (7.5–15 ms).

### 3.6 Advertising

- Advertise whenever fewer than 2 phones are connected, including while connected to the camera.
- Advertising packet: flags + **complete list of 128-bit service UUIDs containing `6E7A0001-…`** (iOS background scanning only finds devices by service UUID).
- Scan response: complete local name `GEOPIX-<label>`.
- Interval 100 ms for the first 30 s after boot or disconnect, then 500 ms.

### 3.7 Pairing and bonding

- `NimBLEDevice::setSecurityAuth(true /*bond*/, true /*MITM*/, true /*SC*/)`; `setSecurityIOCap(BLE_HS_IO_DISPLAY_ONLY)`.
- New bonds only while the existing **Setting › Phone Link** screen is open. Show the 6-digit passkey there (`onPassKeyDisplay`); iOS shows the system pairing dialog where the user types it.
- Outside that screen, reject unknown peers (`onConnect`: if not bonded and not in Phone Link → disconnect). Bonded phones reconnect any time.
- Keep up to 4 phone bonds; "Forget smartphone" (`bt.fp`) deletes phone bonds only, not the camera bond.

## 4. Router (STA) + mDNS

- WiFi mode `WIFI_AP_STA` when credentials exist and SoftAP is on, otherwise `WIFI_STA`. SoftAP default: on when no credentials are stored, off 5 min after STA connects with no AP clients (re-enable with `act ap 1` or from the box menu).
- Store `ssid`/`pass` in NVS (namespace `geopix`, keys `sta.s`, `sta.p`). Reconnect with backoff 2→30 s.
- mDNS: host `geopix-<label lowercase>` (e.g. `geopix-a.local`), service **`_geopix._tcp`** port 80, TXT: `label=A`, `name=Geopix A`, `fw=2.3`, `path=/ws`, `host=geopix-a`.
- The WebSocket server and `POST /update` must listen on both interfaces (they do if bound to `0.0.0.0`).
- On the router, firmware upload works the same as on SoftAP: `POST http://<ip>/update`, only from MENU, first byte `0xE9`.
- Before an upload the app opens `ws://192.168.4.1/ws`, sends `hi` and reads `st.me` and `st.mode` from the snapshot: it uploads only to the box it is linked to, and only in `MENU` (else it sends `open` -1 and waits). There is no firmware transfer over Bluetooth.

## 5. Acceptance tests (with the iOS app)

1. Fresh box, no router: app finds it over BLE, pairs with the passkey, shows status, Start/Stop works over BLE.
2. Lock the phone during AUTO SHOOT: Dynamic Island shot count keeps rising for 10+ minutes.
3. In the app: Device › Router WiFi › enter SSID/password → `sta` goes 1 → 2, `ip` filled, app switches to "WiFi (router)" within 5 s.
4. Walk out of BLE range but stay on the router: control keeps working.
5. Turn the router off: app falls back to BLE without user action.
6. Sony camera paired over BLE at the same time: shutter latency unchanged while the phone is connected.
7. `hi` with the current `sc`: `snap` has no `sections`; with a stale `sc`: full `snap`.

## 6. Matching firmware 01A (v2.2, checked 2026-12-13)

What the current code does, and where each part of this spec plugs in.

| Today in 01A | Change |
|---|---|
| BLE is **Bluedroid** (Arduino `BLEDevice`) in `src/remote/` (Sony client, phone HID) and `factory_test/components/ft_ble_test.cpp` | Move all of it to **NimBLE-Arduino 1.4.x** (`h2zero/NimBLE-Arduino@^1.4.3`; works with `espressif32@6.3.1` / Arduino core 2.0.x). The API is nearly a rename (`BLEDevice`→`NimBLEDevice`, `BLEClient`→`NimBLEClient`, no `BLE2902` needed). Bluedroid and NimBLE cannot run together, so this is one switch. Frees tens of KB of heap, which matters with `PL_MIN_HEAP 40000` |
| `RemoteManager`: **one target at a time** (Sony or phone HID), BLE off after `BLE_AUTO_OFF_MS` (60 s) without a link | New module `src/app_link/app_link.{h,cpp}` owns `NimBLEDevice::init`, the server and the Geopix service, and stays on whenever a phone is bonded or Phone Link pairing is open. `RemoteManager` keeps its one-camera-target logic but no longer calls `deinit`; its auto-off only stops camera linking. Phone HID adds its HID service to the same `NimBLEServer` |
| Phone Link (`src/phone_link/phone_link.cpp`): httpd `/ws`, `RxMsg` queue drained by the main loop, `sendText(fd, …)` with `PL_LOCAL (-2)` = all WebSocket clients | Add a pseudo fd **`PL_BLE (-3)`**. BLE RX writes go through the same `jStr`/`parseMsg` path into `s_rx` (from the NimBLE host task: same threading rule as httpd, never touch modes directly). `sendText(PL_BLE, …)` = chunked notify (§3.3). `sendText(PL_LOCAL, …)` also notifies subscribed BLE centrals. `ping` → `pong` answered in the BLE write callback like the WebSocket handler does |
| `hi` → `RxMsg 'N'` → `sendSnap(fd)` with `"ui"` = HTML ETag | Parse `k` from `hi`; add `"sc"` to `sendSnap`; skip the `sections` loop when `k == sc` |
| Phone Link is switched on in SETTING; WiFi turns off after 10 min with no phone | The Bluetooth service does not depend on that switch. SoftAP stays as it is (on demand + auto-off); `act ap` switches it from the app |
| `PL_STATUS_FAST_MS 200` (5 Hz during Trail Mode for the live chart) | On BLE cap `st` at 2 Hz in Trail Mode, 1 Hz otherwise |
| **ESP-NOW is pinned to channel 1** (`MB_ESPNOW_CHANNEL`, `PL_CHANNEL`); SoftAP shares it | A STA link to a router forces the radio onto **the router's channel**. v1 rule: Multi Box / Box Link work on the router only if the router's 2.4 GHz channel is 1. Report it as `snap.dev.ch` (router channel) so the app can warn; while Multi Box or Box Link runs on another channel, the box drops STA (the app then falls back to BLE). A later version can move ESP-NOW to the router's channel on every box |
| OTA mode already joins routers as a station and saves passwords in NVS namespace `wifi` (key = CRC32 of the SSID, `savePassword()` / `getSavedPassword()` in `ota_update.cpp`) | Reuse those helpers for `net`; also store the chosen SSID (`wifi` / `sta.s`) so the box rejoins at boot. OTA can then use the same saved network |
| mDNS: `MDNS.begin("geopix")` + `_http._tcp`, only while Phone Link's SoftAP is up | Host `geopix-<label>` (two boxes on one router must not collide), add `_geopix._tcp` with the TXT keys of §4, run on the STA interface too |

Suggested order (each step builds and can be flashed on its own):
1. NimBLE migration of Sony + phone HID only, no new features; check shutter latency and heap.
2. `app_link` GATT service + `PL_BLE` in Phone Link (status, set, act, pairing with passkey).
3. `sc` schema id and `hi` with `k`.
4. Router STA + `net` frame + mDNS `_geopix._tcp` + channel rule.

## 7. Box UI: CONNECT on the launcher (proposal, owner idea 2026-12-13)

Move Phone Link out of SETTING into its own launcher card **CONNECT**, and gather every link there. DinMeter screen 240 × 135, rotary encoder + button, ASCII text only (gpx_fonts).

```
CONNECT
 PHONE    BLE  iPhone-Tuan   *        <- bonded phone, connected
 ROUTER   Home-5G  192.168.1.42       <- STA state from snap.dev.sta/ip
 BOX WIFI ON   GEOPIX-B  2 clients    <- SoftAP (Phone Link)
```

Each row opens a small page:
- **PHONE**: Pair new phone (opens the pairing window of §3.7 for 60 s, shows the 6-digit passkey if used), Forget phone, BLE on/off.
- **ROUTER**: status, IP, signal; Forget router. Joining a router is done from the iPhone app (`net` frame over BLE), because typing an SSID on the encoder is slow; the existing OTA keyboard stays as a fallback.
- **BOX WIFI**: SoftAP on/off (Phone Link), QR code for the web UI, channel.
- Camera links stay in TRIGGER (it already has its own tab); CONNECT is only phone, router and box WiFi.

Rules: one status dot per row (green connected, grey off, orange connecting); no new settings logic, only moved screens and status from existing state. Build it after NimBLE step 2 (`app_link`), when PHONE and ROUTER have real state to show. Before that, a first cut can just move Phone Link + QR into CONNECT.

First cut built 2026-12-13 on 01A branch `nimble` (commit 3c4af5e, flashed to box B): CONNECT replaces OTA UPDATE on the launcher with rows Phone Link, Phone Remote, Router (NOT SET), Update, Back. Setting keeps "Box Link" (same Phone Link page). The iOS app keeps its Device tab (owner, 2026-12-13); its Connection card shows Bluetooth / WiFi router / Box WiFi, and Trigger shows camera + phone remote side by side. The box's web page gets a Connect tab instead.

## 8. Several Bluetooth peers at once (owner decision 2026-12-13)

Until v2.2 the box links one Bluetooth target at a time (`st.ble` = OFF / SONY / PHONE): pairing the phone remote drops the Sony link. With NimBLE the box runs them side by side: central to the Sony camera, HID server for the phone remote, and later the `app_link` service for the iOS app (§3). Max 3 connections (`CONFIG_BT_NIMBLE_MAX_CONNECTIONS`).

Firmware:
- Sony and phone remote turn on/off independently; pairing one does not drop the other. 60 s auto-off counts per peer.
- Each shot: Sony first (timing unchanged, camera has priority), then one Volume Up press to the phone. Burst: Sony as now, phone gets one press. Bulb: Sony only.
- TRIGGER > Bluetooth and CONNECT > Phone Remote show each peer's own state.

Snapshot `st` keys for the app (keep the old ones for older apps):

| key | meaning |
|---|---|
| `bs` | Sony link: 0 off, 1 waiting / reconnecting, 2 linked |
| `bh` | phone remote (HID): 0 off, 1 advertising / waiting, 2 linked |
| `ble`, `bleUp` | legacy: first active peer (SONY before PHONE), and whether it is linked |
| `bsT`, `bhT` | seconds left before auto-off of a waiting Sony / phone remote |
| `bleT` | legacy: seconds left before auto-off of a waiting peer (smallest) |

Commands (`set`/`act` keys): `bt.sony` pair/connect camera, `bt.phone` pair phone remote, `bt.so` camera off, `bt.po` phone remote off, `bt.off` both off, `bt.fs` / `bt.fp` forget camera / phone bond (`bhApp` in `st`: 1 = the remote is a phone that also has app control, so both share one bond; then the app offers only `bt.po` and never sends `bt.fp`, and the box should treat `bt.fp` as stop with the bond kept. 0 = another phone: `bt.fp` deletes that phone's bond only. Absent, as in v2.4.1: the app asks the user which phone it is). The app shows per-peer "Turn off" only when `bs`/`bh` exist; otherwise it falls back to one "Turn Bluetooth off" and warns that pairing one side drops the other.

Tests: Sony shutter lag with the phone also linked (compare with Sony alone, Burst 5/10/20 at H), heap with SoftAP + 2 BLE links, Sony auto-reconnect while the phone stays linked.

## 9. Several cameras on one box (`mcV` 1, experimental)

One box fires up to **three shutter targets**: CAM 1-3 and the phone remote (HID) share three places. The app's own control link takes none. No released firmware sends `mcV` yet; send it only once every key below works. The app shows the camera list only when the hub's `st` has `mcV: 1` and three valid rows, waits when `mcV` is 1 but incomplete, and keeps the one-camera cards when `mcV` is absent.

`st` keys, in **every** hub `st` (the app replaces the whole object):

| key | meaning |
|---|---|
| `mcV` | 1 = this section |
| `mcFree` | places that can still be given out, 0-3 |
| `cams` | three rows in CAM order: `[state, brand, half-press ms 0-300, hold ms 5-500, address suffix]`, empty slot `[0,0,0,0,""]` |
| `bh` | phone remote, as in §8; 1 and 2 both hold a place |
| `camN` | optional: three names as advertised when paired (`"ILCE-7M4"`), `""` = unknown |
| `camO` | optional: three flags, bit 1 = own half press, bit 2 = own hold, 0 = follows the shared Focus Delay / Shutter pulse (default after pairing). `cams` always holds the effective ms |
| `mcRev` | optional: 1-65535, random start at boot, bumped when a CAM slot's address or the remote phone changes (not on pause, reconnect or timing) |

State: 0 empty, 1 scanning, 2 connecting, 3 ready, 4 paused, 5 reconnecting, 6 full, 7 none found, 8 several found, 9 open failed, 10 save failed. Brand: 0 none, 1 Sony, 2 Canon, 3 Nikon.

| `act` key | `v` | effect |
|---|---|---|
| `mc.p1`-`mc.p3` | 0 | scan and pair into an empty slot, brand detected by the box |
| `mc.c1`-`mc.c3` / `mc.d1`-`mc.d3` | 0 | reconnect / pause (gives the place back) |
| `mc.f1`-`mc.f3` | 0 | unassign the slot, bond kept |
| `mc.h1`-`mc.h3` | 0-300 | own half-press lead, ms (not Nikon); -1 = back to shared, only with `camO` |
| `mc.w1`-`mc.w3` | 5-500 | own full-press hold, ms; -1 = back to shared, only with `camO` |
| `bt.phone` / `bt.po` | 0 | phone remote on / stop (bond kept) |
| `mc.t1` | 1-14 | fire this group once, no wired output: bits 1, 2, 4 = CAM 1-3, 8 = phone; at most 3 bits, all ready, else `err` |

- The box never drops a target to make room for another one.
- Owner decision 2026-12-23 (firmware after v2.5.1): the box looks for a paired camera for 2 minutes (after power-on, `mc.c*`, or a lost link), then pauses it by itself: state 4, place given back, the app shows Connect. This pause is not saved, a restart looks again; a pause by the user is saved. Camera scans and connects stop the app's advertising, so an endless search kept a returning phone out.
- When `st` has `mcRev`, the app adds `"r": <mcRev>` to every `mc.*` act. If `r` is present and differs from the current value, do nothing and answer `{"t":"err","k":"…","msg":"Cameras changed. Check the list."}`. Without `r`, act as above.
- An `ack` to `mc.p*` only means the request was queued (wait for state 3); an `ack` to `mc.t1` only means the command was handled, not that a photo exists. Neither side repeats a group shot on its own.

### What opens the app link

The app saves a box and opens the link only after: Info read with a non-empty `label` and integer `proto` ≥ 1, then a hub `snap` that contains `st`. Until then it repeats `hi` every 4 s for about 30 s. A box → app frame over 64 KiB, or with a header other than `0x00` / `0x01`, is dropped up to its last piece.

## 10. Box name (owner decision 2026-12-23)

The user names a box `GEOPIX-TNA-01`: `GEOPIX-` is fixed, then 1 to 3 letters A-Z, `-`, and a number from 01 to 99 (always two digits). Only `TNA-01` is stored and sent. It is shown over Bluetooth, on the box and in the app.

- Set on the box, or by the app with `{"t":"name","n":"TNA-01"}` (`""` removes it). Reply `{"t":"ack","k":"name"}` or `{"t":"err","k":"name","msg":"…"}`. Renaming keeps the link and every pairing.
- Info carries `"nm":"TNA-01"`, left out when there is no name. `dev` always carries `"nm"`, in the hub's `snap` and in every `st`, `""` when there is none; without the key the app does not offer to rename.
- The one-letter name (`me`, `label`) stays: Multi Box, box WiFi and mDNS use it as before.
