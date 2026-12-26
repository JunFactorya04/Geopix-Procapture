# Media V3 provenance

- [alpha2go v0.3.0](https://github.com/Knallli/alpha2go/tree/02883425c9445c653b2950210187cdd1547320c2) · Apache-2.0. The unmodified ptpip/sonyremote.go, LICENSE and NOTICE are under alpha2go. GeoPix adapted the content transfer portions into SonyRemoteContents.swift, with checked parsing and session and slot selection. The synthetic fixtures use the upstream encoder. SonyLiveStream.swift (live-view stream, property 0xD278) and the Sony part of CameraClock.swift (operations 0x9248 and 0x9249) are own code written from alpha2go's protocol notes. No Go runtime, SSH library or Sony SDK is linked.
- [open-eos-control](https://github.com/js051/open-eos-control/tree/30d29a690cf1eef79429c2ef77363c8e1f3ec44b) · Canon CCAPI reference only. See OpenEOS/LICENSE. No external Canon client is linked.

# Camera looks provenance

- [sony-a7r5-custom-firmware](https://github.com/Hearts-Ace/sony-a7r5-custom-firmware/tree/a6dec4bce5acfb8f12c6cd87169fda7704564b2a/m4-filters) · MIT. The 166 A7 IV colour files are baked into GeopixProCapture/Looks/CameraLooks.bin by Tools/looks/bake.py; their published ΔE00 figures are in CameraLooks.json.
- [a7c2-tools](https://github.com/QAQLeonard/a7c2-tools/tree/781c369768e5b7ea005c168700d1eb7e832e2ca9/src/looks) · src/looks is MIT. Its Standard baseline and grid response are read while baking and are not in the app.
- [sony-look-bridge](https://github.com/751K/sony-look-bridge/tree/02cec23dd48efeb5f9c7a951fd8aca90331dd423) · MIT. Description of the colour path that Tools/looks/convert_looks.py follows, and of the table format in Lightroom profiles (LightroomExport.swift, written anew).

Licences are in ThirdParty/looks. Camera and film names say which look a file imitates. They are trademarks of their owners, who have no part in this app.

# Star detection provenance

- [StarKit](https://github.com/adomore/StarKit/tree/4a622e1) · MIT. SkyStars.swift finds stars the way its crates/starkit-core/src/detect.rs does, rewritten in Swift. Licence in ThirdParty/starkit. Alignment and star trails (SkyDrift, StarTrail.swift) are own code.

Preserve the upstream license and attribution files in source distributions. Include Apache 2.0 and alpha2go NOTICE in app acknowledgments before binary distribution.
