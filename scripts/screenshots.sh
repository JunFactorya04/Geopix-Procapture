#!/usr/bin/env bash
# Boots an iPhone simulator, runs the app in its built-in demo box and screenshots every screen.
# Usage: scripts/screenshots.sh <path to .app> <output dir>
set -euo pipefail
APP="$1"; OUT="$2"
BUNDLE=tw.geopix.procapture
mkdir -p "$OUT"

UDID=$(xcrun simctl list devices available -j | python3 -c '
import json,sys
d=json.load(sys.stdin)["devices"]
best=None
for rt,devs in d.items():
    if "iOS-26" not in rt: continue
    for x in devs:
        if x["name"].startswith("iPhone") and "Pro" in x["name"] and "Max" not in x["name"]:
            best=(rt,x["udid"],x["name"])
if not best:
    for rt,devs in d.items():
        if "iOS" in rt:
            for x in devs:
                if x["name"].startswith("iPhone"): best=(rt,x["udid"],x["name"])
print(best[1]); print(best, file=sys.stderr)
')
xcrun simctl boot "$UDID" || true
xcrun simctl bootstatus "$UDID" -b
xcrun simctl status_bar "$UDID" override --time "9:41" --batteryState charged --batteryLevel 100 --wifiBars 3 --cellularBars 4 || true
xcrun simctl install "$UDID" "$APP"
[ -z "${ONLY_BOOT:-}" ] || exit 0

shot() { # name appearance tab detail demoMode [extra launch arguments]
  local name=$1 look=$2 tab=$3 detail=$4 mode=$5
  shift 5
  xcrun simctl ui "$UDID" appearance "$look"
  xcrun simctl terminate "$UDID" "$BUNDLE" 2>/dev/null || true
  xcrun simctl launch "$UDID" "$BUNDLE" -demo -place.tab "$tab" -place.detail "$detail" -demoMode "$mode" ${@+"$@"} >/dev/null
  sleep 7
  xcrun simctl io "$UDID" screenshot "$OUT/$name.png"
  echo "shot $name"
}

shot 01_dashboard        light dashboard ""     "AUTO SHOOT"
shot 02_control          light control   ""     "AUTO SHOOT"
shot 02b_auto_ramp_ai     light control  _ramp  "TIMELAPSE" -demoCamera sony
shot 02c_auto_ramp_ai_dark dark control  _ramp  "TRAIL MODE"
shot 03_auto_shoot       light control   as     "AUTO SHOOT"
shot 04_trail            light control   tl     "TRAIL MODE"
shot 04b_trail_camera    light control   tl     "TRAIL MODE" -demoCamera sony
shot 04c_trail_ramp      light control   tl     "TRAIL MODE" -demoCamera sony -demoRamp YES
shot 04d_trail_ramp_two  dark  control   tl     "TRAIL MODE" -demoCamera two -demoRamp YES
shot 05_multi_box        light control   mb     "MULTI BOX"
shot 05b_multi_box_ramp  light control   mb     "MULTI BOX" -demoCamera two -demoRamp YES
shot 06_timelapse        light control   tp     "TIMELAPSE"
shot 06b_timelapse_camera light control  tp     "TIMELAPSE" -demoCamera sony
shot 06c_timelapse_ramp   light control  tp     "TIMELAPSE" -demoCamera sony -demoRamp YES
shot 06d_timelapse_ramp_dark dark control tp    "TIMELAPSE" -demoCamera sony -demoRamp YES
shot 07_trigger          light control   tr     "AUTO SHOOT"
# One box with three cameras (mcV 1), and one camera on each of three boxes.
shot 07b_trigger_multicam      light control tr "AUTO SHOOT" -multiCam
shot 07c_trigger_multicam_dark dark  control tr "AUTO SHOOT" -multiCam
shot 07d_trigger_three_boxes   light control tr "AUTO SHOOT" -triggerFleet
shot 08_sleep_wake       light control   sw     "AUTO SHOOT"
shot 09_setting          light control   st     "AUTO SHOOT"
shot 10_update           light control   ota    "AUTO SHOOT"
shot 10b_update_wifi     light control   ota    "AUTO SHOOT" -demoUpdate
shot 11_boxes            light control   _add   "AUTO SHOOT"
shot 12_live_connect     light live      ""     "AUTO SHOOT"
shot 13_device           light device    ""     "AUTO SHOOT"
# Network: the card in the Device tab, the sheet with two linked cameras, another camera at a known address.
shot 13b_device_network      light device ""     "AUTO SHOOT" -demoNetwork home -demoCamera sony -demoNetworkCard YES
shot 13c_network             light device ""     "AUTO SHOOT" -demoNetwork home -demoCamera two -demoNetworkOpen YES
shot 13d_network_different   dark  device ""     "AUTO SHOOT" -demoNetwork home -demoCamera stranger -demoNetworkOpen YES
# Team: owner with a simulated router, a running session, a guest's invitation.
shot 13e_team_owner          light device ""     "AUTO SHOOT" -demoNetwork home -demoTeam owner
shot 13f_team_session        light device ""     "AUTO SHOOT" -demoNetwork home -demoTeam session
shot 13g_team_invite         dark  device ""     "AUTO SHOOT" -demoNetwork home -demoTeam invite
shot 14_dashboard_dark   dark  dashboard ""     "TRAIL MODE"
shot 15_live_connect_dark dark live      ""     "AUTO SHOOT"
shot 16_trail_dark       dark  control   tl     "TRAIL MODE"
# One camera console (simulated a7 IV feed through the real frame pipeline), then two cameras live.
shot 17_live_console_sony    light live ""  "AUTO SHOOT" -demoCamera sony
shot 17b_live_sony_refused  dark  live ""  "AUTO SHOOT" -demoCamera refused
shot 18_live_grid_two        light live ""  "AUTO SHOOT" -demoCamera two
shot 19_live_console_dark    dark  live ""  "AUTO SHOOT" -demoCamera sony
shot 21_live_grid_two_dark   dark  live ""  "AUTO SHOOT" -demoCamera two
# Review of the shots pulled from the camera (demo photos).
shot 20_photo_review         light live ""  "AUTO SHOOT" -demoReview YES
shot 20b_review_focus        light live ""  "AUTO SHOOT" -demoReview YES -demoReviewFocus YES
shot 20c_review_full_frame   dark  live ""  "AUTO SHOOT" -demoReview YES -demoReviewFullFrame YES
shot 20d_review_landscape    dark  live ""  "AUTO SHOOT" -demoReview YES -demoReviewFocus YES -demoReviewLandscape YES
# Video mode recording, landscape full screen (one camera, then two split), the box sheet with
# one-tap Auto Shoot, and the Device tab in dark mode.
shot 22_live_video           light live ""  "AUTO SHOOT" -demoCamera sony -demoVideo YES
shot 22b_live_video_lut      light live ""  "AUTO SHOOT" -demoCamera sony -demoVideo STBY -live.lut.look Euro_Film -live.lut.level 70
shot 22c_live_video_format   dark  live ""  "AUTO SHOOT" -demoCamera sony -demoVideo FORMAT
shot 22d_live_video_full     dark  live ""  "AUTO SHOOT" -demoCamera sony -demoVideo STBY -demoFullScreen YES -live.lut.look Euro_Film -live.lut.level 70
shot 06e_star_focus       light control  tp     "TIMELAPSE" -demoCamera sony -demoIdle -demoStars YES
shot 23_live_fullscreen      dark  live ""  "AUTO SHOOT" -demoCamera sony -demoFullScreen YES
shot 24_live_split_full      dark  live ""  "AUTO SHOOT" -demoCamera two -demoFullScreen YES
shot 25_live_box_sheet       light live ""  "MENU"       -demoCamera sony -demoBoxSheet A
shot 26_device_dark          dark  device ""   "AUTO SHOOT"
shot 27_auto_shoot_dark      dark  control as  "AUTO SHOOT"
# Media tab: the library (with a transfer running), the import sheet's card picker, dark mode.
shot 28_media                light media ""   "AUTO SHOOT" -demoTransfer YES
shot 29_media_card           light media ""   "AUTO SHOOT" -demoMediaImport YES -demoMediaCard YES
shot 30_media_import         light media ""   "AUTO SHOOT" -demoMediaImport YES
shot 31_media_dark           dark  media ""   "AUTO SHOOT"
# Photo editor (looks + before/after, Adjust cells + ring, Export), and the card picker's Protected filter.
shot 32_editor_looks         light media ""   "AUTO SHOOT" -demoEditor Looks
shot 33_editor_adjust        dark  media ""   "AUTO SHOOT" -demoEditor Adjust
shot 34_editor_export        light media ""   "AUTO SHOOT" -demoEditor Export
shot 35_media_detail_edited  light media ""   "AUTO SHOOT" -demoMediaDetail YES
shot 36_media_card_protected light media ""   "AUTO SHOOT" -demoMediaImport YES -demoMediaCard YES -demoCardShow Protected
shot 37_editor_looks_dark    dark  media ""   "AUTO SHOOT" -demoEditor Looks
shot 38_editor_color         light media ""   "AUTO SHOOT" -demoEditor Color
shot 39_editor_video_trim    light media ""   "AUTO SHOOT" -demoEditor Trim
shot 40_media_inbox_strip    light media ""   "AUTO SHOOT" -demoInbox YES
shot 41_media_inbox          light media ""   "AUTO SHOOT" -demoInbox YES -demoInboxOpen YES
shot 43_editor_frame_3d       light media ""   "AUTO SHOOT" -demoEditor Frame -demoFrame 3D
shot 45_editor_frame_float    light media ""   "AUTO SHOOT" -demoEditor Frame -demoFrame Float
shot 44_editor_signature      dark  media ""   "AUTO SHOOT" -demoEditor Frame -demoFrame Border -demoFramePart Signature
# Media › Photo and Video: the editor inside the tab, camera looks by group.
shot 46_media_edit            light media ""   "AUTO SHOOT" -demoMediaEdit YES -demoEditor Looks -demoLook cam:NC-XE5
shot 46b_media_edit_kodak     dark  media ""   "AUTO SHOOT" -demoMediaEdit YES -demoEditor Looks -demoLook cam:PORTRA400-B
shot 46c_media_edit_adjust    light media ""   "AUTO SHOOT" -demoMediaEdit YES -demoEditor Adjust -demoLook cam:VN
shot 46d_media_edit_mono      light media ""   "AUTO SHOOT" -demoMediaEdit YES -demoEditor Looks -demoLook cam:NGRAPH
shot 47_media_edit_curve      dark  media ""   "AUTO SHOOT" -demoMediaEdit YES -demoEditor Curve -demoLook cam:PORTRA400-B
shot 47b_media_edit_grade     light media ""   "AUTO SHOOT" -demoMediaEdit YES -demoEditor Grade -demoLook cam:PORTRA400-B
shot 47c_media_edit_mask      light media ""   "AUTO SHOOT" -demoMediaEdit YES -demoEditor Mask -demoLook cam:PORTRA400-B
shot 48_media_edit_detail     light media ""   "AUTO SHOOT" -demoMediaEdit YES -demoEditor Adjust -demoAdjust Detail -demoLook cam:NC-XE5
shot 48b_media_edit_sharpen   dark  media ""   "AUTO SHOOT" -demoMediaEdit YES -demoEditor Adjust -demoAdjust Sharpen -demoLook cam:NC-XE5
shot 48c_media_full_screen    dark  media ""   "AUTO SHOOT" -demoMediaEdit YES -demoEditor Looks -demoFullScreen YES -demoLook cam:PORTRA400-B
shot 49_media_video_speed     light media ""   "AUTO SHOOT" -demoMediaEdit YES -demoEditor Speed
shot 49b_media_video_crop     light media ""   "AUTO SHOOT" -demoMediaEdit YES -demoEditor Crop
shot 49c_media_video_sound    dark  media ""   "AUTO SHOOT" -demoMediaEdit YES -demoEditor Sound
shot 49d_media_video_trim     light media ""   "AUTO SHOOT" -demoMediaEdit YES -demoEditor Trim
# Effect: each light on the demo photo, two on the demo clip.
n=0
for light in "Black Mist" "Light Mist" Anamorphic Rays Star Leak Film VHS Glitch Dust Snow Rain Embers Bokeh; do
  n=$((n + 1))
  shot "50_${n}_effect_photo"  light media ""   "AUTO SHOOT" -demoMediaEdit YES -demoEditor Effect -demoLook cam:NC-XE5 -demoLight "$light"
done
shot 50b_effect_clip         dark  media ""   "AUTO SHOOT" -demoMediaEdit YES -demoMediaPage video -demoEditor Effect -demoLight "Black Mist,Anamorphic"
shot 50c_effect_lens_blur     light media ""   "AUTO SHOOT" -demoMediaEdit YES -demoEditor Effect -demoLook cam:NC-XE5 -demoBlur YES
shot 50e_effect_depth         light media ""   "AUTO SHOOT" -demoMediaEdit YES -demoEditor Effect -demoLook cam:NC-XE5 -demoDepth YES
shot 50f_look_neon_night      dark  media ""   "AUTO SHOOT" -demoMediaEdit YES -demoEditor Looks -demoLook Neon_Night -demoDepth YES
shot 50d_skin                 light media ""   "AUTO SHOOT" -demoMediaEdit YES -demoEditor Skin -demoLook cam:PORTRA400-B
# Timeline: the rows, a template, sounds for the cuts.
shot 51_timeline              light media ""   "AUTO SHOOT" -demoMediaEdit YES -demoMediaPage video -demoTimelineEdit Timeline
shot 51b_timeline_template    dark  media ""   "AUTO SHOOT" -demoMediaEdit YES -demoMediaPage video -demoTimelineEdit Template
shot 51c_timeline_sound       light media ""   "AUTO SHOOT" -demoMediaEdit YES -demoMediaPage video -demoTimelineEdit Sound
shot 42_media_inbox_steps    dark  media ""   "AUTO SHOOT" -demoInbox YES -demoMediaImport YES -demoInboxSteps YES
