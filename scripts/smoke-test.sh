#!/usr/bin/env bash
#
# smoke-test.sh — pre-release integration gate for the godot-purchase plugin.
#
# Boots godot-purchase-demo the way a real game does (autoload instantiation →
# shop.gd._ready() → register() → initialize() → AppleAdapter → StoreKit
# product-load round-trip) and asserts — from captured logs — that the plugin
# initialized, the Apple adapter came up, and products loaded. This is the
# command a dev agent runs before claiming "the plugin works."
#
# Mirrors the shape of ../cordova-plugin-purchase/scripts/smoke-test.sh
# (FOV-468): ensure_* / run_* / assert_markers / add_result / cleanup trap.
#
# What "pass" means (per target):
#   1. The app launched + the plugin ran:
#        [godot-purchase:boot] autoload ready
#        [godot-purchase:boot] initialize(platforms=[APPLE_APPSTORE])
#   2. The Apple adapter came up (success-path only, exclusive with `load failed`):
#        [godot-purchase:adapter] APPLE_APPSTORE ready
#   3. The product-load round-trip completed:
#        [godot-purchase:adapter] products loaded: [<ids>]
#   4. A known-good product resolved `valid` (hard on Apple-sandbox-reachable
#        targets; demote with GOD_SMOKE_APPLE_VALIDITY=soft while iterating
#        offline / on CI):
#        [godot-purchase:adapter] product=<id> valid
#
# Usage:
#   scripts/smoke-test.sh                            # macOS (the default target)
#   scripts/smoke-test.sh --target macos             # explicit
#   scripts/smoke-test.sh --target macos --no-build  # reuse the built dylib
#   scripts/smoke-test.sh --target ios               # iOS sim (P1-3):
#                                                     # export→xcodebuild→simctl launch
#   scripts/smoke-test.sh --target ios-device        # iOS device (P1-5):
#                                                     # export→xcodebuild→devicectl
#                                                     # install/launch→idevicesyslog
#   scripts/smoke-test.sh --target ios-build         # iOS build-only (FOV-1975):
#                                                     # plugin .a → export → unsigned
#                                                     # xcodebuild; no launch, no asserts
#   scripts/smoke-test.sh --timeout 45               # seconds to capture after launch
#   scripts/smoke-test.sh --keep-running             # don't tear down at end
#   GODOT_IOS_APP_STORE_TEAM_ID=XXXXXXXXXX scripts/smoke-test.sh --target ios
#   GOD_SMOKE_APPLE_VALIDITY=soft scripts/smoke-test.sh
#
# Prerequisites (host precheck runs in the script):
#   - macOS on arm64 (the .gdextension ships macos.arm64 only).
#   - swift + godot (4.7) on PATH (override with SWIFT= / GODOT=).
#   - macOS: addons/godot-purchase/bin/libgodot-purchase.dylib present (gitignored;
#     built if absent). No export templates needed: uses `godot --path`, not
#     `--export-release`.
#   - iOS: Xcode + iOS sim runtime + GODOT_IOS_APP_STORE_TEAM_ID (10-char) +
#     the iOS export template (install via Godot → Manage Export Templates).
#     addons/godot-purchase/bin/libgodot-purchase-sim.a is gitignored; built
#     if absent (xcodebuild for iOS Simulator from the sibling plugin repo).
#   - ios-build: Xcode + swift + the iOS export template (the macOS dylib is
#     built too: the exporting editor loads it). No Team ID, device or account:
#     the committed placeholder Team ID is exported as-is and xcodebuild runs
#     with CODE_SIGNING_ALLOWED=NO. Proves the iOS compile/export/link path only.
#   - ios-device: a paired + connected (unlocked) iPhone with Developer Mode on,
#     GODOT_IOS_APP_STORE_TEAM_ID, the iOS export template, a device-signed
#     addons/godot-purchase/bin/libgodot-purchase.a (gitignored; built if
#     absent), and `idevicesyslog` (brew install libimobiledevice) — on iOS
#     Godot's print() goes to os_log, so devicectl's console carries only
#     stderr. See scripts/SMOKE_TESTING.md.
#
# Exit codes: 0 all green (a SKIPped target is not a failure), 1 an assertion /
# build / launch failed, 2 usage or host-precheck failure, 3 the target was
# ENV/BLOCKED — the environment (no sandbox account, no products, signing) could
# not be exercised, which is not a plugin regression (FOV-622 review M3).

set -uo pipefail

# ─── configuration ───────────────────────────────────────────────────────────
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
DEMO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
# The sibling plugin dir: env-overridable. The local checkout is
# godot-plugin-purchase (singular), but the GitHub repo is
# godot-plugin-purchases (plural) — probe both so a fresh clone resolves.
_plugin_dir_for() {  # $1 = demo dir → plugin dir path (empty if none found)
  local _d
  for _d in "$1/../godot-plugin-purchase" "$1/../godot-plugin-purchases"; do
    [ -d "$_d/Sources" ] && { ( cd "$_d" && pwd ); return; }
  done
}
PLUGIN_DIR="${PLUGIN_DIR:-$(_plugin_dir_for "$DEMO_DIR")}"
GODOT="${GODOT:-godot}"
SWIFT="${SWIFT:-swift}"
DYLIB_REL="addons/godot-purchase/bin/libgodot-purchase.dylib"
# iOS simulator static lib (P1-3): the plugin's device .a (from P1-0/FOV-561)
# links iOS-device arm64 code, which the iOS Simulator rejects. The harness
# builds a separate sim .a from the sibling plugin repo (same flow as P1-0
# but for -destination 'generic/platform=iOS Simulator') and swaps it into the
# exported Xcode project before xcodebuild, so the simulator app links the
# sim-compatible plugin objects. Gitignored like the dylib.
SIM_A_REL="addons/godot-purchase/bin/libgodot-purchase-sim.a"
# iOS device static lib (P1-5): the `.gdextension`'s ios.arm64 entry points at
# this file, and `godot --export-release iOS` copies it into the exported Xcode
# project. Not to be confused with the sim .a — the device linker rejects the
# sim slice and the device route must not swap the other one in. Gitignored.
DEVICE_A_REL="addons/godot-purchase/bin/libgodot-purchase.a"
# Known-good App Store Connect sandbox products under bundle cc.fovea.subsdemo
# (FOV-478; CDV goodid_for hard-asserts these for iOS). Hard-#4 requires at
# least one to resolve `valid`.
GOODIDS="demo_weekly_basic one_token"
# Plugin-side reflection regressions (FOV-622). These are never environment:
# a missing property, a failed conversion (Variant -> String/Int64/Double is
# strictly typed), or a VendoredProp/ClassDB mismatch. Defined once so the
# assertion and the device leg's env classifier cannot drift apart.
REFLECTION_REGRESSION_RE="reflection check FAILED|property '.*' missing on |did not convert to "
# iOS sim target device name — matches CDV's IOS_SIM_NAME (FOV-468), so the
# Godot iOS leg reuses the same simulator the Cordova leg boots. Override with
# IOS_SIM_NAME if a different device type is installed.
IOS_SIM_NAME="${IOS_SIM_NAME:-iPhone 17}"
# Apple App Store Team ID for the iOS export (10-char, one-time per-machine
# secret — NEVER committed). export_presets.cfg ships a non-secret
# placeholder; ensure_ios rewrites it into a temp copy from this env var
# before `godot --export-release iOS`. Set GODOT_IOS_APP_STORE_TEAM_ID in the
# shell env (or your CI secret store) before running --target ios.
IOS_TEAM_ID="${GODOT_IOS_APP_STORE_TEAM_ID:-}"
# ── iOS device leg (P1-5, FOV-623) ───────────────────────────────────────────
# idevicesyslog (libimobiledevice) is the marker channel: on iOS Godot writes
# print() to os_log, so `devicectl … launch --console` carries only stderr.
# A stale connection silently drops messages — restart it on an empty capture
# (/opt/shared/knowledge/iaptic/ios-device-testing.md).
IDEVICESYSLOG="${IDEVICESYSLOG:-idevicesyslog}"
# Export + xcodebuild take minutes, so their artifacts live outside $WORK (which
# cleanup deletes): that is what lets --no-build reuse the built .app.
DEVICE_CACHE="${GOD_SMOKE_DEVICE_CACHE:-$DEMO_DIR/.smoke-ios-device}"
# Device to install/launch on: a devicectl name, identifier or UDID. Empty picks
# the connected device; set it when more than one is plugged in.
IOS_DEVICE="${IOS_DEVICE:-}"
DEVICE_ID=""      # devicectl identifier of the selected device
DEVICE_UDID=""    # its hardware UDID (idevicesyslog -u)
BUNDLE_ID=""      # read from the built .app's Info.plist
SYSLOG_PID=""     # idevicesyslog capture process
LAUNCH_PID=""     # `devicectl … launch --console` process (killing it stops the app)
# Why a device run is ENV/BLOCKED rather than FAIL — surfaced in the summary row.
ENV_REASON=""
TARGET_SEL="macos"
NO_BUILD=0
KEEP=0
CAPTURE_SECS=30
WORK="$(mktemp -d -t godot_smoke)"
GODOT_PID=""
LOG=""
GODOT_EXIT=0
# iOS sim flow process handles (P1-3): the log-stream and launch --console-pty
# subprocesses must be reaped on exit; sim_udid tracks a sim we booted (vs one
# that was already booted) so cleanup shuts it down only if we started it.
IOS_LOGPID=""
IOS_LAUNCHPID=""
SIM_UDID=""
SIM_BOOTED=0
# export_presets.cfg swap-in state (M1): if run_ios / run_ios_device swaps the
# demo dir's export_presets.cfg with a Team-ID-rewritten copy, this flag is set
# so the EXIT trap restores the original even on a hard kill / `set -u` abort in
# the narrow window between swap-in and the sequential restore. The original is
# backed up at $WORK/export_presets.orig.cfg.
PRESETS_SWAPPED=0
HEADLESS=0
APPLE_VALIDITY="${GOD_SMOKE_APPLE_VALIDITY:-hard}"
# On any exit (incl. SIGINT), restore a swapped export_presets.cfg, stop
# lingering godot / iOS sim subprocesses, and drop the temp dir. --keep-running
# skips only the teardown: the presets restore must always run, or an
# interruption inside the swap window leaves the real Team ID in the working
# tree (FOV-622 review F13). RETAIN_LOGS=1 is set by main() when a run ends
# red or env-blocked without --keep-running: a log-retention request, not a
# teardown skip — processes the run booted (godot, sim, device launcher) are
# still reaped, only $WORK survives (FOV-556 review item 2). Under
# --keep-running main() leaves RETAIN_LOGS=0, so a red run is kept alive for
# inspection like a green one (FOV-1496).
RETAIN_LOGS=0
cleanup() {
  # M1: restore the original export_presets.cfg if a leg swapped it in.
  # $WORK is still alive at trap time, so the backup is readable even when
  # --keep-running keeps it around.
  if [ $PRESETS_SWAPPED -eq 1 ] && [ -f "$WORK/export_presets.orig.cfg" ]; then
    cp "$WORK/export_presets.orig.cfg" "$DEMO_DIR/export_presets.cfg" 2>/dev/null
  fi
  if [ $KEEP -eq 1 ]; then
    # --keep-running: full teardown skip, only the presets restore ran above.
    # $WORK survives too, so a red run's capture is still there.
    return
  fi
  [ -n "$GODOT_PID" ]    && kill "$GODOT_PID" 2>/dev/null
  [ -n "$IOS_LOGPID" ]   && kill "$IOS_LOGPID" 2>/dev/null
  [ -n "$IOS_LAUNCHPID" ] && kill "$IOS_LAUNCHPID" 2>/dev/null
  # ios-device leg: stopping the launcher forwards SIGTERM to the app on the
  # device (devicectl forwards catchable signals), so the app is not left
  # running on the phone when the harness is interrupted.
  [ -n "$SYSLOG_PID" ]   && kill "$SYSLOG_PID" 2>/dev/null
  [ -n "$LAUNCH_PID" ]   && kill "$LAUNCH_PID" 2>/dev/null
  if [ $SIM_BOOTED -eq 1 ] && [ -n "$SIM_UDID" ]; then
    xcrun simctl shutdown "$SIM_UDID" >/dev/null 2>&1
  fi
  if [ $RETAIN_LOGS -eq 1 ]; then
    info "logs retained for this run at $WORK"
    return
  fi
  rm -rf "$WORK" 2>/dev/null || true
}
trap cleanup EXIT

# ─── logging helpers ─────────────────────────────────────────────────────────
COLOR_RED=$'\033[31m'; COLOR_GRN=$'\033[32m'; COLOR_YLW=$'\033[33m'
COLOR_DIM=$'\033[2m'; COLOR_RST=$'\033[0m'
section() { printf "\n${COLOR_DIM}──── %s ────${COLOR_RST}\n" "$*"; }
info()    { printf "${COLOR_DIM}›${COLOR_RST} %s\n" "$*"; }
warn()    { printf "${COLOR_YLW}! %s${COLOR_RST}\n" "$*"; }
die()     { printf "${COLOR_RED}✗ %s${COLOR_RST}\n" "$*" >&2; }

# ─── arg parsing ─────────────────────────────────────────────────────────────
while [ $# -gt 0 ]; do
  case "$1" in
    --target)       TARGET_SEL="$2"; shift 2;;
    --no-build)     NO_BUILD=1; shift;;
    --keep-running) KEEP=1; shift;;
    --timeout)      CAPTURE_SECS="$2"; shift 2;;
    --headless)     HEADLESS=1; shift;;
    -h|--help)      awk 'NR>1 && /^set -uo pipefail/{exit} NR>1' "$0"; exit 0;;
    *) echo "unknown arg: $1" >&2; exit 2;;
  esac
done

# validate selector values — an unknown/empty value must not silently select
# nothing and exit 0 (a false "all green").
validate_sel() {  # $1=value $2=label $3=allowed-regex
  [[ "$1" =~ $3 ]] || { echo "invalid $2: '$1' (expected: $3)" >&2; exit 2; }
}
validate_sel "$TARGET_SEL" "--target" '^(macos|ios|ios-build|ios-device|android)$'

# Headless trap (hard guard, spec §6.1 / §11 B2): defaultPlatform() returns
# Platform.TEST when DisplayServer.getName() == "headless" (IapStore.swift), so
# a headless macOS run creates NO AppleAdapter and markers #2/#3/#4 never fire —
# a working tree would false-red, and a broken-autoload run would fail for the
# wrong reason. macOS runs require a display server.
if [ "$TARGET_SEL" = "macos" ] && [ $HEADLESS -eq 1 ]; then
  die "headless refused for --target macos: a headless run selects Platform.TEST and never creates the Apple adapter (markers #2/#3/#4 can't fire). Re-run without --headless — macOS runs require a display server."
  exit 2
fi

# P0 ships the macOS-native gate. The iOS leg (P1) runs the full
# export→xcodebuild→simctl flow (P1-3, FOV-562). Android (P2) is gated on
# GooglePlayAdapter + a resolved native-build path and stays not-implemented.
if [ "$TARGET_SEL" = "android" ]; then
  die "--target android is not implemented yet (P2, gated on GooglePlayAdapter + a native-build path). Use --target macos."
  exit 2
fi

# results table. SKIP = the target is not runnable on this host (no device);
# ENV/BLOCKED = it ran but the environment (sandbox account, products, signing)
# could not be exercised — neither is a plugin regression, and both are kept out
# of the FAIL count so a red run stays meaningful (FOV-622 review M3).
declare -a RESULTS=()
PASS=0; FAIL=0; SOFT=0; SKIP=0; BLOCKED=0

add_result() {  # $1=target $2=status [$3=detail]
  RESULTS+=("$1|$2|${3:-}")
  case "$2" in
    PASS) PASS=$((PASS+1));;
    "PASS (soft)") PASS=$((PASS+1)); SOFT=$((SOFT+1));;
    SKIP) SKIP=$((SKIP+1));;
    "ENV/BLOCKED") BLOCKED=$((BLOCKED+1));;
    *) FAIL=$((FAIL+1));;
  esac
}

# ─── host precheck (hard, spec §3.6) ─────────────────────────────────────────
ensure_macos() {
  [ "$(uname -m)" = "arm64" ] || { warn "host is $(uname -m), not arm64 — the .gdextension declares macos.arm64 only"; return 1; }
  command -v "$SWIFT" >/dev/null 2>&1 || { warn "swift not found on PATH (override with SWIFT=...)"; return 1; }
  command -v "$GODOT" >/dev/null 2>&1 || { warn "godot not found on PATH (override with GODOT=...)"; return 1; }
  # Presence is hard (above); version is a soft warn on purpose — the demo
  # targets the 4.7 line (P1-1, FOV-559), but 4.7.x patches should still load
  # the arm64 dylib, so the run isn't gated on an exact version.
  local ver; ver="$("$GODOT" --version 2>/dev/null)"
  [[ "$ver" == 4.7* ]] || warn "godot is '$ver', not 4.7.x — tested against 4.7.stable"
  # The macOS dylib is gitignored; fresh clones / CI don't have it. If absent,
  # build it from the sibling plugin repo and copy it into bin/.
  local dylib="$DEMO_DIR/$DYLIB_REL"
  if [ ! -f "$dylib" ]; then
    if [ $NO_BUILD -eq 1 ]; then warn "dylib missing and --no-build set: $dylib"; return 1; fi
    [ -d "$PLUGIN_DIR" ] || { warn "plugin dir not found at $PLUGIN_DIR (needed to build the dylib)"; return 1; }
    info "dylib missing (gitignored) — building from $PLUGIN_DIR …"
    ( cd "$PLUGIN_DIR" && "$SWIFT" build ) || { warn "swift build failed"; return 1; }
    # Ask SwiftPM where it put the product: Swift 6.4's swiftbuild backend uses
    # .build/out/Products/Debug, older ones .build/arm64-apple-macosx/debug.
    local built; built="$(cd "$PLUGIN_DIR" && "$SWIFT" build --show-bin-path)/libgodot-purchase.dylib"
    [ -f "$built" ] || { warn "build produced no dylib at $built"; return 1; }
    mkdir -p "$(dirname "$dylib")"
    cp "$built" "$dylib" || { warn "failed to copy dylib into bin/"; return 1; }
    info "dylib built + copied to $DYLIB_REL"
  fi
  return 0
}

# ─── iOS precheck (P1-2, FOV-563 + P1-3, FOV-562) ───────────────────────────
# Verifies the host has everything the iOS export→xcodebuild→simctl flow needs:
# xcode/simctl, an iOS simulator runtime, the target sim device (reusing CDV's
# IOS_SIM_NAME), a Team ID for export, and the plugin's sim .a (built if
# missing from the sibling plugin repo, same as ensure_macos builds the dylib).
# Returns 0 if all present; 1 (with a pointed warn) if any is missing.
ensure_ios() {
  command -v xcrun >/dev/null 2>&1 || { warn "xcrun not found — Xcode / Command Line Tools missing (iOS export needs Xcode)"; return 1; }

  # iOS sim runtime — the export→xcodebuild→simctl flow runs on this. Xcode
  # installs it via Settings → Platforms → iOS; on a fresh machine it may be
  # absent. `xcrun simctl runtime download/add <build>` is possible but needs a
  # specific build number, so we surface the manual path rather than guess.
  local runtimes; runtimes="$(xcrun simctl list runtimes 2>/dev/null)"
  if ! printf '%s' "$runtimes" | grep -q 'com.apple.CoreSimulator.SimRuntime.iOS'; then
    warn "no iOS simulator runtime installed — install one via Xcode → Settings → Platforms → iOS (or 'xcrun simctl runtime download/add <build>')"
    return 1
  fi
  info "iOS sim runtime present ($(printf '%s' "$runtimes" | grep -o 'iOS [0-9.]*' | tr '\n' ' '))"

  # Target sim device — reuses CDV's iPhone 17 (IOS_SIM_NAME), so the Godot leg
  # boots the same sim the Cordova leg does. Ships with Xcode; missing only if
  # the runtime was uninstalled. Match by name across all runtimes (CDV pattern).
  # $IOS_SIM_NAME is passed as argv, not interpolated into the Python source, so
  # a value containing a quote can't break the literal.
  local sim_udid
  sim_udid="$(xcrun simctl list devices available -j 2>/dev/null | python3 -c '
import sys, json
d = json.load(sys.stdin); name = sys.argv[1]
for devs in d["devices"].values():
    for dev in devs:
        if dev.get("isAvailable") and dev.get("name") == name:
            print(dev["udid"]); sys.exit()
' "$IOS_SIM_NAME" 2>/dev/null)"
  if [ -z "$sim_udid" ]; then
    warn "no available '$IOS_SIM_NAME' simulator (set IOS_SIM_NAME to an installed device type)"
    return 1
  fi
  SIM_UDID="$sim_udid"
  info "sim device: $IOS_SIM_NAME ($SIM_UDID)"

  # Team ID for export — export_presets.cfg ships a non-secret placeholder;
  # run_ios rewrites it into a temp copy before `godot --export-release iOS`.
  # We check the env is set here so the precheck fails early instead of at
  # export time.
  _ensure_team_id "--target ios" || return 1

  # Plugin sim .a — P1-0 built the device .a only; the simulator needs its own
  # slice (iOS-device arm64 code is rejected by the iOS Simulator linker). The
  # harness builds it from the sibling plugin repo if absent, same pattern as
  # ensure_macos builds the dylib. --no-build skips the build.
  local sim_a="$DEMO_DIR/$SIM_A_REL"
  if [ ! -f "$sim_a" ]; then
    if [ $NO_BUILD -eq 1 ]; then warn "sim .a missing and --no-build set: $sim_a"; return 1; fi
    _build_ios_lib "$sim_a" 'generic/platform=iOS Simulator' Debug-iphonesimulator ios_sim || return 1
  fi
  return 0
}

# ─── iOS device precheck (P1-5, FOV-623) ────────────────────────────────────
# Everything the devicectl route needs that is not the plugin: a paired +
# connected device, a Team ID, the export template, idevicesyslog (the marker
# channel) and a device-signed plugin .a. Reported as SKIP when there is no
# device to run on and as ENV/BLOCKED when the environment is at fault, so a
# red run is not mistaken for a plugin regression (FOV-622 review M3).
# Returns: 0 = ready, 1 = SKIP (no device), 2 = ENV/BLOCKED, 3 = FAIL (the
# plugin's own .a does not build). Sets ENV_REASON for the 2 case.
ensure_ios_device() {
  command -v xcrun >/dev/null 2>&1 || { ENV_REASON="xcrun not found (Xcode / Command Line Tools missing)"; warn "${ENV_REASON}"; return 2; }
  command -v "$IDEVICESYSLOG" >/dev/null 2>&1 || {
    ENV_REASON="idevicesyslog not found — Godot's print() reaches os_log on iOS, so it is the only marker channel (brew install libimobiledevice, or set IDEVICESYSLOG=)"
    warn "${ENV_REASON}"; return 2; }
  # The device-list parser is python3 (below and in run_ios_device). If it is
  # missing, the parse produces nothing and the leg would report SKIP/exit 0 —
  # indistinguishable from "no device attached". Fail loudly instead
  # (FOV-556 review item 4).
  command -v python3 >/dev/null 2>&1 || { ENV_REASON="python3 not found (needed to parse 'devicectl list devices --json')"; warn "${ENV_REASON}"; return 2; }

  # Paired + connected device. A paired-but-unplugged device cannot be installed
  # to, and this target is local/agent-only, so its absence is a SKIP.
  local dev_json="$WORK/devices.json"
  xcrun devicectl list devices --json-output "$dev_json" >/dev/null 2>&1 \
    || { ENV_REASON="xcrun devicectl list devices failed"; warn "${ENV_REASON}"; return 2; }
  # $IOS_DEVICE is passed as argv, not interpolated into the Python source
  # (same pattern as $IOS_SIM_NAME above).
  local dev_info
  dev_info="$(python3 -c '
import sys, json
sel, path = sys.argv[1], sys.argv[2]
devices = json.load(open(path)).get("result", {}).get("devices", [])
matches = []
for d in devices:
    props, conn = d.get("deviceProperties", {}), d.get("connectionProperties", {})
    name, ident = props.get("name", ""), d.get("identifier", "")
    udid = d.get("hardwareProperties", {}).get("udid", "")
    if sel and sel not in (name, ident, udid):
        continue
    if props.get("developerModeStatus") != "enabled":
        matches.append("no-developer-mode|%s|%s|%s" % (name, ident, udid)); continue
    if conn.get("pairingState") != "paired":
        matches.append("unpaired|%s|%s|%s" % (name, ident, udid)); continue
    if conn.get("tunnelState") != "connected":
        matches.append("not-connected|%s|%s|%s" % (name, ident, udid)); continue
    print("ok|%s|%s|%s" % (name, ident, udid)); sys.exit()
print(matches[0] if matches else "none")
' "$IOS_DEVICE" "$dev_json" 2>/dev/null)"
  local state dev_name
  IFS='|' read -r state dev_name DEVICE_ID DEVICE_UDID <<< "$dev_info"
  case "$state" in
    ok)
      info "device: $dev_name ($DEVICE_UDID)";;
    no-developer-mode)
      ENV_REASON="device '$dev_name' is paired but Developer Mode is off (Settings → Privacy & Security → Developer Mode)"
      warn "${ENV_REASON}"; return 2;;
    unpaired)
      ENV_REASON="device '$dev_name' is not paired — accept the trust prompt on the device (or 'xcrun devicectl manage pair')"
      warn "${ENV_REASON}"; return 2;;
    not-connected)
      warn "device '$dev_name' is paired but not connected — plug it in (devicectl state 'connected')"
      return 1;;
    none)
      warn "no paired+connected iOS device${IOS_DEVICE:+ matching '$IOS_DEVICE'} (see 'xcrun devicectl list devices')"
      return 1;;
    *)
      # The parser prints a state on every successful path ('none' included),
      # so empty/unknown output means it crashed or devicectl's JSON schema
      # moved — never a SKIP/exit 0 (FOV-556 review item 4, FOV-1496).
      ENV_REASON="could not parse 'xcrun devicectl list devices' output"
      warn "${ENV_REASON}"; return 2;;
  esac

  _ensure_team_id "--target ios-device" || { ENV_REASON="GODOT_IOS_APP_STORE_TEAM_ID missing or not 10 chars"; return 2; }
  _ios_template_zip >/dev/null || { ENV_REASON="no Godot iOS export template installed"; return 2; }

  # --no-build reuses the .app a previous run left in the cache — but only a
  # fresh one: the cached .app embeds the plugin .a that was current when it
  # was built, so a stale .app would smoke-test plugin code that is no longer
  # in the tree. Same freshness contract as the .a below (FOV-556 review
  # item 5).
  if [ $NO_BUILD -eq 1 ]; then
    local cached_app; cached_app="$(_device_cached_app)"
    if [ -z "$cached_app" ]; then
      ENV_REASON="--no-build: no cached device .app under $DEVICE_CACHE (run once without --no-build: export + xcodebuild produce it)"
      warn "${ENV_REASON}"; return 2
    fi
    if [ -n "$(find "$PLUGIN_DIR/Sources" "$PLUGIN_DIR/Vendor" "$PLUGIN_DIR/Package.swift" -newer "$cached_app" -print -quit 2>/dev/null)" ]; then
      ENV_REASON="--no-build: cached device .app ($cached_app) is older than the plugin source — run once without --no-build to rebuild it"
      warn "${ENV_REASON}"; return 2
    fi
  fi

  # Plugin device .a — the .gdextension's ios.arm64 entry; `godot
  # --export-release iOS` copies it into the exported Xcode project. Rebuilt
  # when missing or older than the plugin source: this artifact *is* the plugin
  # under test, so a stale one would smoke-test code that is no longer in the
  # tree. A build failure is a plugin failure (FAIL), not environment drift.
  local dev_a="$DEMO_DIR/$DEVICE_A_REL"
  if [ ! -f "$dev_a" ] || _plugin_source_newer_than "$dev_a"; then
    if [ $NO_BUILD -eq 1 ]; then
      ENV_REASON="device .a missing or older than the plugin source, and --no-build is set: $dev_a"
      warn "${ENV_REASON}"; return 2
    fi
    _build_ios_lib "$dev_a" 'generic/platform=iOS' Debug-iphoneos ios_device || return 3
  fi
  return 0
}

# The .app from the current/last device run. Export + xcodebuild artifacts live
# outside $WORK (which cleanup deletes) precisely so --no-build can reuse them.
_device_cached_app() {
  find "$DEVICE_CACHE/dd/Build/Products" -name '*.app' -path '*Debug-iphoneos*' \
    -not -path '*Intermediates*' -print -quit 2>/dev/null
}

# Signing / provisioning / destination failures in an xcodebuild log are
# environment state (Apple ID not signed into Xcode, device UDID not yet in the
# team profile, expired profile, device unplugged), not plugin regressions.
_xcodebuild_env_failure() {  # $1 = xcodebuild log
  grep -qE 'No profiles for|No signing certificate|requires a development team|Provisioning profile .* (does not|doesn.t) (include|support)|Unable to find a destination matching|Failed to register bundle identifier' "$1"
}

# Export the demo to an iOS Xcode project at $1. The Team ID is rewritten into a
# temp copy of export_presets.cfg, which is swapped into the demo dir for the
# export and restored right after; M1: the EXIT trap restores it too if we die
# in that window, so the real Team ID cannot leak into the working tree. $2 =
# log file.
_export_ios_xcodeproj() {
  local xcodeproj="$1" log="$2"
  local tmp_presets="$WORK/export_presets.cfg"
  cp "$DEMO_DIR/export_presets.cfg" "$tmp_presets" || { warn "cannot read $DEMO_DIR/export_presets.cfg"; return 1; }
  # m6: verify the placeholder is present before sed, so a changed file / an
  # already-written real Team ID surfaces as a clear error instead of silently
  # exporting with a stale value.
  grep -q 'application/app_store_team_id="XXXXXXXXXX"' "$tmp_presets" \
    || { warn "export_presets.cfg placeholder not found — file changed or Team ID already written"; return 1; }
  # Replace the placeholder Team ID with the real one from the env. sed -i ''
  # is the macOS in-place form (GNU sed uses -i without the separate empty arg).
  sed -i '' "s/application\/app_store_team_id=\"XXXXXXXXXX\"/application\/app_store_team_id=\"$IOS_TEAM_ID\"/" "$tmp_presets"
  grep -q "application/app_store_team_id=\"$IOS_TEAM_ID\"" "$tmp_presets" \
    || { warn "Team ID substitution failed in $tmp_presets"; return 1; }
  # Godot reads export_presets.cfg from the project dir; we can't override the
  # path via CLI, so temporarily swap it in the demo dir for the export, then
  # restore the original.
  local orig_presets="$DEMO_DIR/export_presets.cfg"
  cp "$orig_presets" "$WORK/export_presets.orig.cfg"
  cp "$tmp_presets" "$orig_presets"
  PRESETS_SWAPPED=1
  ( cd "$DEMO_DIR" && "$GODOT" --headless --export-release "iOS" "$xcodeproj" >"$log" 2>&1 )
  local export_rc=$?
  cp "$WORK/export_presets.orig.cfg" "$orig_presets"
  PRESETS_SWAPPED=0  # sequential restore done; clear the trap-flag
  [ $export_rc -eq 0 ] || { warn "godot --export-release iOS failed (see $log)"; return 1; }
  return 0
}

# 10-char Apple Team ID for the iOS export (never committed; also used by
# xcodebuild for signing). $1 = the target being prepared, for the message.
_ensure_team_id() {
  if [ -z "$IOS_TEAM_ID" ]; then
    warn "GODOT_IOS_APP_STORE_TEAM_ID not set — export_presets.cfg has a non-secret placeholder; set your 10-char Apple Team ID in the env before $1 (never commit it)"
    return 1
  fi
  if [ ${#IOS_TEAM_ID} -ne 10 ]; then
    warn "GODOT_IOS_APP_STORE_TEAM_ID is '${#IOS_TEAM_ID}' chars, expected 10 — Apple Team IDs are a 10-character string"
    return 1
  fi
  return 0
}

# True when a plugin source file is newer than the built artifact $1 — a stale
# .a/.dylib would smoke-test code that is no longer in the tree.
_plugin_source_newer_than() {
  [ -n "$PLUGIN_DIR" ] || return 1
  [ -n "$(find "$PLUGIN_DIR/Sources" "$PLUGIN_DIR/Vendor" "$PLUGIN_DIR/Package.swift" \
            -newer "$1" -print -quit 2>/dev/null)" ]
}

# Build the plugin's iOS static .a from the sibling plugin repo for one
# destination. P1-0's flow was `xcodebuild -destination 'generic/platform=iOS'`
# → `ar rcs`; the simulator mirrors it with 'generic/platform=iOS Simulator'.
# The SwiftGodot code-generator plugin and macro validation must be skipped
# (-skipPackagePluginValidation -skipMacroValidation) or xcodebuild rejects
# them for the iOS-Simulator build context.
# $1 = output .a path, $2 = xcodebuild -destination, $3 = products subdir
# (Debug-iphoneos / Debug-iphonesimulator), $4 = label (log/dd naming).
_build_ios_lib() {
  local out="$1" dest="$2" prod_sub="$3" label="$4"
  [ -d "$PLUGIN_DIR" ] || { warn "plugin dir not found at $PLUGIN_DIR (needed to build the $label .a)"; return 1; }
  command -v xcodebuild >/dev/null 2>&1 || { warn "xcodebuild not found (needed to build the $label .a)"; return 1; }
  info "$label .a missing/stale (gitignored) — building from $PLUGIN_DIR …"
  local dd="$WORK/${label}_build" log="$WORK/${label}_build.log"
  ( cd "$PLUGIN_DIR" && \
    xcodebuild -scheme godot-purchase \
      -destination "$dest" \
      -configuration Debug build \
      -derivedDataPath "$dd" \
      -skipPackagePluginValidation -skipMacroValidation \
      >"$log" 2>&1 ) || { warn "xcodebuild ($label: $dest) failed — see $log"; return 1; }
  # Archive the runtime .o's (same modules as P1-0's device .a flow).
  local prod="$dd/Build/Products/$prod_sub"
  local objs="" obj
  for obj in godot-purchase.o godot-purchase-vendor-apple.o SwiftGodot.o SwiftGodotRuntime.o ExtensionApi.o GDExtension.o; do
    [ -f "$prod/$obj" ] && objs="$objs $prod/$obj"
  done
  [ -n "$objs" ] || { warn "$label build produced no .o files in $prod"; return 1; }
  mkdir -p "$(dirname "$out")"
  ar rcs "$out" $objs 2>/dev/null || { warn "ar rcs failed for the $label .a"; return 1; }
  info "$label .a built + copied to ${out#$DEMO_DIR/}"
  return 0
}

# Path to the installed Godot iOS export template zip (only --export-release
# consumes it). Diagnostics go to stderr so the caller's $() captures only the
# path.
_ios_template_zip() {
  local _w; _w() { printf "${COLOR_YLW}! %s${COLOR_RST}\n" "$*" >&2; }
  local ver; ver="$("$GODOT" --version 2>/dev/null)"
  local base="$HOME/Library/Application Support/Godot/export_templates"
  local zip=""
  # Try exact version match (e.g. 4.7.stable), then any installed version's
  # ios.zip (m8: the previous `${ver%%.*}.*.stable` glob was dead — `*` inside
  # double quotes isn't expanded by `for` or `[ -f ]`; the `ls` fallback saved
  # it but the arm was misleading).
  [ -f "$base/$ver/ios.zip" ] && zip="$base/$ver/ios.zip"
  if [ -z "$zip" ]; then
    zip="$(ls "$base/"*/ios.zip 2>/dev/null | tail -1)"
  fi
  [ -n "$zip" ] || { _w "no iOS export template found — install via Godot → Editor → Manage Export Templates"; return 1; }
  printf '%s\n' "$zip"
}

_detect_template_sim_arch() {
  # Sends diagnostics to stderr so the caller's $() captures only the arch
  # string on stdout (warn() writes to stdout, which would pollute the capture).
  local _w; _w() { printf "${COLOR_YLW}! %s${COLOR_RST}\n" "$*" >&2; }
  local zip; zip="$(_ios_template_zip)" || return 1
  # Extract the sim slice. Godot 4.7 ships `ios-arm64_x86_64-simulator` as the
  # only sim slice dir; a future arm64-only template might use `ios-arm64-simulator`.
  # m8: list the xcframework's sim slice dirs from the zip and pick the first,
  # rather than hardcoding the dir name. The awk regex escapes `/` inside the
  # bracket expression (`[^\/]`) — an unescaped `/` terminates the awk regex.
  local sim_dir; sim_dir="$(unzip -l "$zip" 2>/dev/null | awk '
    /libgodot\.ios\.release\.xcframework\/[^\/]*-simulator\// {
      n = split($4, p, "/"); print p[1]"/"p[2]; exit
    }')"
  [ -n "$sim_dir" ] || { _w "no sim slice dir found in $zip (m8: xcframework layout changed?)"; return 1; }
  local extract_path="$sim_dir/libgodot.a"
  unzip -o "$zip" "$extract_path" -d "$WORK" >/dev/null 2>&1 \
    || { _w "failed to extract sim slice ($extract_path) from $zip"; return 1; }
  local sim_lib="$WORK/$extract_path"
  [ -f "$sim_lib" ] || { _w "no sim slice at $extract_path in $zip"; return 1; }
  lipo -archs "$sim_lib" 2>/dev/null | tr -d ' '
}

# ─── launch + capture ────────────────────────────────────────────────────────
run_macos() {
  LOG="$WORK/macos.log"
  info "launching godot — capturing ${CAPTURE_SECS}s → $LOG"
  # GOD_SMOKE_CATALOG makes shop.gd register the known-good sandbox catalog
  # (iap_catalog.smoke.tres) instead of the quickstart's pro_unlock catalog.
  GOD_SMOKE_CATALOG="res://iap_catalog.smoke.tres" \
    "$GODOT" --path "$DEMO_DIR" --verbose >"$LOG" 2>&1 &
  GODOT_PID=$!

  # Sleep the capture window, but detect an early crash so we don't wait the
  # full timeout on a godot that already segfaulted (e.g. a dylib load failure).
  local elapsed=0
  while [ $elapsed -lt "$CAPTURE_SECS" ]; do
    if ! kill -0 "$GODOT_PID" 2>/dev/null; then
      wait "$GODOT_PID" 2>/dev/null; GODOT_EXIT=$?
      warn "godot exited early (code $GODOT_EXIT) after ${elapsed}s"
      GODOT_PID=""
      return 1
    fi
    sleep 1
    elapsed=$((elapsed+1))
  done
  # --keep-running (spec §8: "don't kill sim/app at end"): leave godot alive so
  # a dev can poke the live app, and keep the temp dir + log. The EXIT trap
  # also skips cleanup when KEEP=1, so the process isn't reaped on exit.
  if [ $KEEP -eq 1 ]; then
    info "capture window done — godot left running (--keep-running); log at $LOG"
    return 0
  fi
  kill "$GODOT_PID" 2>/dev/null
  wait "$GODOT_PID" 2>/dev/null; GODOT_EXIT=$?
  GODOT_PID=""
  return 0
}

# ─── assertions (spec §4 / §5) ───────────────────────────────────────────────
# $1 = log file, $2 = space-separated known-good product ids
assert_markers() {
  local log="$1" goodids="$2"
  local missing=0 soft=""
  # `load failed` is the failure path; it is mutually exclusive with the
  # success-path `APPLE_APPSTORE ready` (spec §4 H2).
  local load_failed=0
  grep -qE '\[godot-purchase:adapter\] load failed' "$log" && load_failed=1

  check() {  # $1 = label, $2 = pattern
    if grep -qE "$2" "$log"; then printf "  ${COLOR_GRN}✓${COLOR_RST} %s\n" "$1"
    else printf "  ${COLOR_RED}✗${COLOR_RST} %s\n" "$1"; missing=1; fi
  }

  check "app launched + plugin ran (autoload ready)" '\[godot-purchase:boot\] autoload ready'
  check "plugin initialized" '\[godot-purchase:boot\] initialize\(platforms=\[APPLE_APPSTORE\]\)'
  # The adapter validates its reflected property names against ClassDB on every
  # boot (FOV-622). Assert that it *ran* — so a leg where the adapter is never
  # constructed cannot pass vacuously — and hard-fail when it reports a mismatch:
  # a reflection drift is a plugin regression, never an environment shortfall.
  # Matches both the success line and `reflection check FAILED: ...`, so a drift
  # fails *this* leg for the right reason (the regression branch below) instead of
  # being misreported as "the check never ran".
  check "reflection check ran (adapter constructed)" '\[godot-purchase:adapter\] reflection check( FAILED)?:'
  if grep -qE "$REFLECTION_REGRESSION_RE" "$log"; then
    printf "  ${COLOR_RED}✗${COLOR_RST} %s\n" "reflected property reads are intact (drift reported by the adapter)"; missing=1
  fi
  check "product-load round-trip completed" '\[godot-purchase:adapter\] products loaded:'

  # #2 is success-path only. If `load failed` fired, the adapter never came up
  # the success way — flag it explicitly rather than grepping for a `ready` that
  # (correctly) won't be there.
  if [ $load_failed -eq 1 ]; then
    printf "  ${COLOR_RED}✗${COLOR_RST} APPLE_APPSTORE adapter ready (load failed — success-path only)\n"; missing=1
  else
    check "APPLE_APPSTORE adapter ready (success-path)" '\[godot-purchase:adapter\] APPLE_APPSTORE ready'
  fi

  # #4 — known-good product resolved `valid`. Hard unless
  # GOD_SMOKE_APPLE_VALIDITY=soft (mirrors CDV's CDV_SMOKE_IOS_VALIDITY).
  local any_valid=0 id
  for id in $goodids; do
    if grep -qE '\[godot-purchase:adapter\] product='"$id"' valid' "$log"; then
      printf "  ${COLOR_GRN}•${COLOR_RST} product '%s' resolved (valid)\n" "$id"; any_valid=1
    else
      printf "  ${COLOR_DIM}•${COLOR_RST} product '%s' not seen as valid\n" "$id"
    fi
  done
  if [ $any_valid -eq 0 ]; then
    if [ "$APPLE_VALIDITY" = "soft" ]; then
      soft="no known-good product resolved valid (App Store Connect / sandbox dependent)"
      printf "  ${COLOR_YLW}•${COLOR_RST} %s\n" "$soft"
    else
      printf "  ${COLOR_RED}✗${COLOR_RST} no known-good product resolved valid (GOD_SMOKE_APPLE_VALIDITY=hard)\n"; missing=1
    fi
  fi

  [ $missing -eq 1 ] && return 1
  [ -n "$soft" ] && return 2
  return 0
}

# ─── one target ──────────────────────────────────────────────────────────────
run_macos_combo() {
  section "macos — boot + launch + verify"
  info "demo:    $DEMO_DIR"
  info "plugin:  ${PLUGIN_DIR:-<missing>}"
  info "work:    $WORK"
  info "validity: $APPLE_VALIDITY"
  ensure_macos || { add_result macos FAIL "host precondition"; return; }
  run_macos    || { add_result macos FAIL "launch (godot exited early; see $LOG)"; return; }
  assert_markers "$LOG" "$GOODIDS"; local rc=$?
  case $rc in
    0) add_result macos PASS;;
    2) add_result macos "PASS (soft)";;
    *) add_result macos FAIL "assert (see $LOG)";;
  esac
}

# ─── iOS target (P1-3, FOV-562) ──────────────────────────────────────────────
# Full flow: godot --export-release iOS → .xcodeproj → xcodebuild -sdk
# iphonesimulator → .app → xcrun simctl boot/install/launch --console-pty →
# capture unified log + stdout → assert_markers. Mirrors CDV's run_ios (FOV-468).
run_ios() {
  LOG="$WORK/ios.log"
  local xcodeproj="$WORK/ios_export.xcodeproj"
  local export_dir="$WORK/ios_export"
  # ── 1. Export: rewrite Team ID into a temp copy of export_presets.cfg, then
  # godot --export-release iOS → .xcodeproj. The export path basename becomes
  # the Xcode scheme name, so use a stable name (not a random tmp path).
  info "exporting iOS Xcode project → $xcodeproj"
  _export_ios_xcodeproj "$xcodeproj" "$WORK/ios_export.log" || return 1
  info "exported: $(basename "$xcodeproj")"

  # ── 2. Swap the plugin .a: the device .a (from P1-0) is iOS-device arm64; the
  # simulator needs its own slice. The export copies the device .a into the
  # xcodeproj; we replace it with the sim .a (built in ensure_ios) so xcodebuild
  # links sim-compatible plugin objects. The Godot template's libgodot.a
  # xcframework handles the sim slice internally; only our plugin .a needs the
  # swap.
  local sim_a="$DEMO_DIR/$SIM_A_REL"
  local exported_a="$export_dir/addons/godot-purchase/bin/libgodot-purchase.a"
  if [ -f "$exported_a" ] && [ -f "$sim_a" ]; then
    cp "$sim_a" "$exported_a"
    info "swapped plugin .a → sim slice"
  fi

  # ── 3. Detect the Godot template's sim arch and build for it. Godot 4.7.stable
  # ships x86_64-only sim code (GH-118161); Apple Silicon sims are arm64-only.
  # If the archs don't match, fail with a clear message instead of a cryptic
  # linker/install error.
  local tmpl_arch; tmpl_arch="$(_detect_template_sim_arch)"
  [ -n "$tmpl_arch" ] || { warn "could not detect Godot template sim arch"; return 1; }
  local host_arch; host_arch="$(uname -m)"
  info "template sim arch: $tmpl_arch (host: $host_arch)"
  # The build arch must match the template's sim slice, not the host. On Intel
  # Macs with x86_64 template, this is x86_64; on Apple Silicon with a future
  # arm64 template, this will be arm64.
  local build_arch="$tmpl_arch"
  # If the template has both arm64 and x86_64 (a fat sim slice), prefer the
  # host arch so the sim runs natively without Rosetta.
  if printf '%s' "$tmpl_arch" | grep -q 'arm64' && printf '%s' "$tmpl_arch" | grep -q 'x86_64'; then
    build_arch="$host_arch"
  fi
  # Apple Silicon check: if the template only has x86_64 but the host is arm64,
  # the iOS Simulator can't run the app natively. Rosetta 2 can run x86_64 iOS
  # sim apps as an opt-in "Rosetta Simulator" destination
  # (`xcodebuild -downloadPlatform iOS -architectureVariant universal`), but
  # that is not the default and adds friction. Fail with a clear message
  # pointing at both options.
  if [ "$build_arch" = "x86_64" ] && [ "$host_arch" = "arm64" ]; then
    warn "Godot's iOS template ships x86_64-only simulator code, but this host is arm64 — the iOS Simulator on Apple Silicon runs arm64 natively. Two unblock paths: (a) build Godot from source with arm64 sim support (GH-118161), or (b) install the Universal iOS Simulator runtime via 'xcodebuild -downloadPlatform iOS -architectureVariant universal' and select the Rosetta Simulator destination."
    return 1
  fi

  # ── 4. xcodebuild: .xcodeproj → .app for the sim.
  local dd="$WORK/ios_sim_build"
  local scheme; scheme="$(basename "$xcodeproj" .xcodeproj)"
  info "xcodebuild → .app (arch=$build_arch)…"
  ( xcodebuild -project "$xcodeproj" -scheme "$scheme" \
      -configuration Debug -sdk iphonesimulator \
      -destination 'generic/platform=iOS Simulator' \
      -derivedDataPath "$dd" \
      ARCHS="$build_arch" \
      CODE_SIGNING_ALLOWED=NO \
      build >"$WORK/ios_xcbuild.log" 2>&1 ) || {
    warn "xcodebuild failed — tail of $WORK/ios_xcbuild.log:" >&2
    tail -20 "$WORK/ios_xcbuild.log" >&2
    return 1
  }

  # ── 5. Find the .app, boot the sim, install + launch.
  local app; app="$(find "$dd/Build/Products" -name '*.app' -path '*Debug-iphonesimulator*' -not -path '*Intermediates*' -print -quit 2>/dev/null)"
  [ -d "$app" ] || { warn "no .app (Debug-iphonesimulator) under $dd"; return 1; }
  info "APP: ${app#$dd/}"
  local bid; bid="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist" 2>/dev/null)"
  [ -n "$bid" ] || { warn "no CFBundleIdentifier in $app"; return 1; }
  info "bundle: $bid"

  # M2: only reuse a booted sim if it is the validated $SIM_UDID (ensure_ios
  # picked iPhone 17). If a *different* sim is booted, boot the validated one
  # unconditionally — installing/launching on an arbitrary booted device
  # would validate the wrong sim (an iPad, a different iOS, …).
  local booted; booted="$(xcrun simctl list devices booted -j 2>/dev/null | python3 -c '
import sys,json
d=json.load(sys.stdin)
for devs in d["devices"].values():
    for dev in devs:
        if dev.get("state")=="Booted": print(dev["udid"]); sys.exit()
' 2>/dev/null)"
  if [ "$booted" = "$SIM_UDID" ]; then
    info "sim already booted: $SIM_UDID"
  else
    if [ -n "$booted" ]; then
      info "a different sim ($booted) is booted — booting $SIM_UDID instead"
    else
      info "booting simulator ${SIM_UDID}…"
    fi
    # m5: check boot exit — "already booted" races would otherwise set
    # SIM_BOOTED=1 and cleanup would shutdown a sim we didn't start.
    xcrun simctl boot "$SIM_UDID" >/dev/null 2>&1
    local boot_rc=$?
    # simctl boot returns 0 on success, or a specific "already booted" code
    # (149 on current Xcode) — treat both as "we own it for cleanup".
    [ $boot_rc -eq 0 ] || [ $boot_rc -eq 149 ] || { warn "simctl boot $SIM_UDID failed (rc=$boot_rc)"; return 1; }
    SIM_BOOTED=1
  fi
  xcrun simctl bootstatus "$SIM_UDID" -b >/dev/null 2>&1

  xcrun simctl install "$SIM_UDID" "$app" >/dev/null 2>&1 || { warn "simctl install failed"; return 1; }
  xcrun simctl terminate "$SIM_UDID" "$bid" >/dev/null 2>&1

  # ── 6. Capture from BOTH sources (CDV pattern): the unified log catches
  # OS-level / StoreKit messages; `launch --console-pty` catches the app's
  # stdout (GDScript print() → Godot stdout → console-pty).
  ( xcrun simctl spawn "$SIM_UDID" log stream --level debug --style compact \
      > "$WORK/ios_unified.log" 2>&1 ) & IOS_LOGPID=$!
  sleep 1
  # M3: pass GOD_SMOKE_CATALOG to the app at runtime. `simctl launch` does not
  # support --set-env; it reads SIMCTL_CHILD_<VAR> from the calling env and
  # injects it into the launched process. shop.gd:10 reads
  # OS.get_environment("GOD_SMOKE_CATALOG") at runtime (not export time), so
  # without this the app loads the default pro_unlock catalog, never registers
  # the known-good ids, and marker #4 can never fire — the gate would always
  # fail (hard) or PASS(soft)-vacuously, defeating the test.
  SIMCTL_CHILD_GOD_SMOKE_CATALOG="res://iap_catalog.smoke.tres" \
    xcrun simctl launch --console-pty "$SIM_UDID" "$bid" \
      > "$WORK/ios_stdout.log" 2>&1 & IOS_LAUNCHPID=$!
  info "launched (GOD_SMOKE_CATALOG injected via SIMCTL_CHILD_); capturing ${CAPTURE_SECS}s (unified log + app stdout)…"
  # m7: poll for early crash (mirrors run_macos) instead of sleeping the full
  # window on an app that already exited.
  local elapsed=0
  while [ $elapsed -lt "$CAPTURE_SECS" ]; do
    if ! kill -0 "$IOS_LAUNCHPID" 2>/dev/null; then
      wait "$IOS_LAUNCHPID" 2>/dev/null
      warn "simctl launch exited early after ${elapsed}s"
      IOS_LAUNCHPID=""
      break
    fi
    sleep 1
    elapsed=$((elapsed+1))
  done
  kill "$IOS_LOGPID" 2>/dev/null;  IOS_LOGPID=""
  xcrun simctl terminate "$SIM_UDID" "$bid" >/dev/null 2>&1
  [ -n "$IOS_LAUNCHPID" ] && kill "$IOS_LAUNCHPID" 2>/dev/null; IOS_LAUNCHPID=""
  # Combine both logs for assert_markers.
  cat "$WORK/ios_unified.log" "$WORK/ios_stdout.log" 2>/dev/null > "$LOG"
  return 0
}

# ─── iOS combo (P1-3, FOV-562) ───────────────────────────────────────────────
run_ios_combo() {
  section "ios — export → xcodebuild → simctl launch + verify"
  info "demo:    $DEMO_DIR"
  info "plugin:  ${PLUGIN_DIR:-<missing>}"
  info "sim:     $IOS_SIM_NAME"
  info "work:    $WORK"
  info "validity: $APPLE_VALIDITY"
  if [ -n "$IOS_TEAM_ID" ]; then info "team id:  <set, ${#IOS_TEAM_ID} chars>"; else info "team id:  <GODOT_IOS_APP_STORE_TEAM_ID not set>"; fi
  ensure_ios || { add_result ios FAIL "host precondition (sim runtime / device / Team ID / sim .a)"; return; }
  run_ios    || { add_result ios FAIL "build/launch (see $WORK/ios_*.log)"; return; }
  assert_markers "$LOG" "$GOODIDS"; local rc=$?
  case $rc in
    0) add_result ios PASS;;
    2) add_result ios "PASS (soft)";;
    *) add_result ios FAIL "assert (see $LOG)";;
  esac
}

# ─── iOS device target (P1-5, FOV-623) ───────────────────────────────────────
# The path verified by the P1-4 spike (FOV-622): export → device `xcodebuild
# -allowProvisioningUpdates` → `devicectl device install` → `devicectl device
# process launch` with the catalog injected → `idevicesyslog` capture →
# assert_markers. No sim .a swap: the export ships the device slice.
# Returns: 0 = ran, 1 = FAIL (build/install/launch), 2 = ENV/BLOCKED.
run_ios_device() {
  LOG="$WORK/ios_device.log"
  local xcodeproj="$DEVICE_CACHE/ios_export.xcodeproj"
  local dd="$DEVICE_CACHE/dd"
  local app="" scheme

  if [ $NO_BUILD -eq 1 ]; then
    app="$(_device_cached_app)"
    info "reusing cached app: ${app#$DEVICE_CACHE/}"
  else
    # ── 1. Export → .xcodeproj (Team ID swapped in from the env, restored after).
    mkdir -p "$DEVICE_CACHE"
    info "exporting iOS Xcode project → $xcodeproj"
    _export_ios_xcodeproj "$xcodeproj" "$WORK/ios_device_export.log" || return 1
    info "exported: $(basename "$xcodeproj")"

    # ── 2. Build the device slice. -allowProvisioningUpdates lets the team
    # provisioning profile pick up a newly-plugged device's UDID (needed once
    # per device); Debug is the configuration the P1-4 flow verified, and the
    # SIGTRAP/regression signal is configuration-independent (`assert` survives
    # -O, nothing sets -Ounchecked).
    scheme="$(basename "$xcodeproj" .xcodeproj)"
    info "xcodebuild → .app (device arm64)…"
    ( xcodebuild -project "$xcodeproj" -scheme "$scheme" \
        -configuration Debug -destination 'generic/platform=iOS' \
        -derivedDataPath "$dd" -allowProvisioningUpdates \
        build >"$WORK/ios_device_xcbuild.log" 2>&1 ) || {
      if _xcodebuild_env_failure "$WORK/ios_device_xcbuild.log"; then
        ENV_REASON="xcodebuild could not sign/provision — Apple ID signed into Xcode, device UDID in the team profile, valid profile (see $WORK/ios_device_xcbuild.log)"
        warn "${ENV_REASON}"
        return 2
      fi
      warn "xcodebuild failed — tail of $WORK/ios_device_xcbuild.log:" >&2
      tail -20 "$WORK/ios_device_xcbuild.log" >&2
      return 1
    }
    app="$(_device_cached_app)"
  fi
  [ -d "$app" ] || { warn "no device .app (Debug-iphoneos) under $DEVICE_CACHE/dd"; return 1; }
  info "APP: ${app#$DEVICE_CACHE/}"
  BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist" 2>/dev/null)"
  [ -n "$BUNDLE_ID" ] || { warn "no CFBundleIdentifier in $app"; return 1; }
  info "bundle: $BUNDLE_ID"

  # ── 3. Install. Failures here are signing/device state (the .app bundle
  # itself cannot be broken by plugin code) → environment, not a regression.
  info "installing on ${DEVICE_ID}…"
  xcrun devicectl device install app --device "$DEVICE_ID" "$app" >"$WORK/ios_device_install.log" 2>&1 || {
    ENV_REASON="devicectl install failed (signing/trust/device state) — see $WORK/ios_device_install.log"
    warn "${ENV_REASON}"
    return 2
  }

  # ── 4. Capture. The markers come from idevicesyslog, not the console: on iOS
  # Godot writes print() to os_log, so `launch --console` carries only stderr
  # (Swift traps). Start the capture *before* the launch or the early lines are
  # lost.
  local syslog="$WORK/ios_device_syslog.log"
  info "starting idevicesyslog capture (-u $DEVICE_UDID)…"
  # Started as the background job itself (no subshell wrapper) so $SYSLOG_PID is
  # the tool's own PID and killing it cannot orphan a capture still holding the
  # device's syslog relay — a stale connection silently drops messages.
  "$IDEVICESYSLOG" -u "$DEVICE_UDID" > "$syslog" 2>&1 & SYSLOG_PID=$!
  sleep 1

  # DEVICECTL_CHILD_<VAR> is the device analogue of SIMCTL_CHILD_: devicectl
  # reads it from the *calling* env and injects it into the app. shop.gd:10
  # reads GOD_SMOKE_CATALOG at runtime, so without it the app loads the default
  # pro_unlock catalog and marker #4 can never fire.
  DEVICECTL_CHILD_GOD_SMOKE_CATALOG="res://iap_catalog.smoke.tres" \
    xcrun devicectl device process launch --device "$DEVICE_ID" \
      --terminate-existing --console "$BUNDLE_ID" \
      > "$WORK/ios_device_console.log" 2>&1 & LAUNCH_PID=$!
  info "launched $BUNDLE_ID (GOD_SMOKE_CATALOG via DEVICECTL_CHILD_); capturing ${CAPTURE_SECS}s (syslog + console)…"
  # Poll for an early exit (crash) instead of sleeping out the window — mirrors
  # run_macos / run_ios. `--console` keeps devicectl attached until the app
  # exits, so the launcher's liveness tracks the app's.
  local elapsed=0
  while [ $elapsed -lt "$CAPTURE_SECS" ]; do
    if ! kill -0 "$LAUNCH_PID" 2>/dev/null; then
      wait "$LAUNCH_PID" 2>/dev/null
      warn "app exited early after ${elapsed}s (see $WORK/ios_device_console.log)"
      LAUNCH_PID=""
      break
    fi
    sleep 1
    elapsed=$((elapsed+1))
  done
  kill "$SYSLOG_PID" 2>/dev/null; wait "$SYSLOG_PID" 2>/dev/null; SYSLOG_PID=""
  # Killing the launcher forwards SIGTERM to the app on the device, so the demo
  # is not left running on the phone — unless --keep-running asked us not to kill
  # it (the flag's documented meaning; the device leg used to ignore it, which
  # matters for the manual purchase check: FOV-622 review F9).
  if [ -n "$LAUNCH_PID" ]; then
    if [ $KEEP -eq 1 ]; then
      info "leaving the app running on the device (--keep-running); the syslog capture has stopped"
      LAUNCH_PID=""
    else
      kill "$LAUNCH_PID" 2>/dev/null; wait "$LAUNCH_PID" 2>/dev/null; LAUNCH_PID=""
    fi
  fi
  # syslog first (the markers), then the console (traps / signal notices).
  cat "$syslog" "$WORK/ios_device_console.log" 2>/dev/null > "$LOG"
  return 0
}

# True when the capture shows an environment shortfall rather than a plugin
# failure, and sets ENV_REASON accordingly. The two are indistinguishable from
# the markers alone, which is exactly how the P1-4 detour happened: a device
# with no sandbox account returns `products loaded: []` and looks identical to a
# plugin that drops every product (FOV-622 review M3).
_device_env_shortfall() {  # $1 = capture log, $2 = devicectl console log
  local log="$1" console="$2"
  # A trap is ours, not the environment's. SIGTERM (15) is excluded: that is our
  # own stop at the end of the capture window, not a crash. Only the app-scoped
  # console can tell us — the idevicesyslog capture is whole-device and carries
  # unrelated processes' assertion chatter.
  grep -qE 'App terminated due to signal (4|5|6|9|10|11)|SIGTRAP|EXC_BREAKPOINT|Fatal error|Assertion failed' "$console" 2>/dev/null && return 1
  # Plugin regressions are never environment. Keyed on the plugin's purpose-built
  # stable lines (not on incidental message text, which is what broke when a
  # marker was renamed across the repo boundary — FOV-622 review M2):
  # `reflection check FAILED` = VendoredProp out of sync with ClassDB, and
  # `property '<name>' missing on ` = a reflected read that returned null.
  if grep -qE "$REFLECTION_REGRESSION_RE" "$log"; then
    return 1
  fi
  # The adapter dropped a product it DID receive (AppleAdapter.swift prints
  # `warning: product with empty product_id dropped (VendoredProp out of sync
  # with ClassDB?)`): a plugin-side name drift, never an environment shortfall.
  # Kept distinct from the reflection check so the classifier still catches the
  # drop when the reflection check itself passes (FOV-556 review item 3).
  if grep -q 'product with empty product_id dropped' "$log"; then
    return 1
  fi
  # Nothing at all from the plugin, but the engine DID log: the extension
  # failed to load (e.g. `Could not find base class _IapStore`) — a plugin
  # failure, not environment drift. Only a capture with no engine output at
  # all is the locked/screen-off / never-booted case.
  if ! grep -q '\[godot-purchase:' "$log"; then
    if grep -qE 'ERROR: Could not find base class|ERROR: (.*gdextension|.*extension)' "$log"; then
      return 1
    fi
    ENV_REASON="the app produced no plugin output — device locked/screen off (devicectl still reports a launch) or the engine never booted"
    return 0
  fi
  # StoreKit returned no products: environment (sandbox account / product
  # availability / storefront). A name drift that makes the adapter drop a
  # product it received is caught above by its own stable line, so this no
  # longer depends on the wording of the drop diagnostic (FOV-556 review item 3).
  if grep -qE '\[godot-purchase:adapter\] products loaded: \[\]' "$log"; then
    if grep -qE 'No account for (TransactionQuery|SubscriptionStatusQuery)' "$log"; then
      ENV_REASON="no sandbox account on the device (storekitd: 'No account for TransactionQuery') — StoreKit answers 0 products, so #4 cannot be asserted"
    else
      ENV_REASON="StoreKit answered 0 products (sandbox account / product availability / storefront) — not a plugin failure; see $LOG"
    fi
    return 0
  fi
  return 1
}

# ─── iOS device combo (P1-5, FOV-623) ────────────────────────────────────────
run_ios_device_combo() {
  section "ios-device — export → xcodebuild → devicectl install/launch + verify"
  info "demo:    $DEMO_DIR"
  info "plugin:  ${PLUGIN_DIR:-<missing>}"
  info "device:  ${IOS_DEVICE:-<first connected>}"
  info "cache:   $DEVICE_CACHE"
  info "work:    $WORK"
  info "validity: $APPLE_VALIDITY"
  if [ -n "$IOS_TEAM_ID" ]; then info "team id:  <set, ${#IOS_TEAM_ID} chars>"; else info "team id:  <GODOT_IOS_APP_STORE_TEAM_ID not set>"; fi

  ensure_ios_device; local ec=$?
  case $ec in
    0) ;;
    1) add_result ios-device SKIP "no paired+connected device"; return;;
    2) add_result ios-device "ENV/BLOCKED" "$ENV_REASON"; return;;
    *) add_result ios-device FAIL "device .a build (plugin compile — see $WORK/ios_device_build.log)"; return;;
  esac

  # $? 2 = environment (signing/install), 1 = our build/launch.
  run_ios_device; local rc=$?
  case $rc in
    0) ;;
    2) add_result ios-device "ENV/BLOCKED" "$ENV_REASON"; return;;
    *) add_result ios-device FAIL "build/launch (see $WORK/ios_device*.log)"; return;;
  esac

  assert_markers "$LOG" "$GOODIDS"; local arc=$?
  case $arc in
    0) add_result ios-device PASS;;
    2) add_result ios-device "PASS (soft)";;
    *) if _device_env_shortfall "$LOG" "$WORK/ios_device_console.log"; then
         add_result ios-device "ENV/BLOCKED" "$ENV_REASON"
       else
         add_result ios-device FAIL "assert (see $LOG)"
       fi;;
  esac
}

# ─── iOS build-only (FOV-1975) ───────────────────────────────────────────────
# Compile + export + link the iOS app without launching or signing it: catches
# Swift iOS compile errors, `.gdextension` ios.* drift, export-preset drift and
# link errors against the Godot template, on any Mac (no device, sandbox account
# or Team ID). The placeholder Team ID in export_presets.cfg is exported as-is.
run_ios_build_combo() {
  section "ios-build — plugin .a → export → unsigned xcodebuild"
  info "demo:    $DEMO_DIR"
  info "plugin:  ${PLUGIN_DIR:-<missing>}"
  info "work:    $WORK"

  command -v xcodebuild >/dev/null 2>&1 || { add_result ios-build FAIL "xcodebuild not found"; return; }
  command -v "$GODOT" >/dev/null 2>&1 || { add_result ios-build FAIL "godot not found on PATH (override with GODOT=...)"; return; }
  _ios_template_zip >/dev/null || { add_result ios-build FAIL "no Godot iOS export template installed"; return; }

  # Use the committed placeholder unless a real Team ID is given (the export only
  # needs *a* 10-char value; nothing is signed).
  IOS_TEAM_ID="${IOS_TEAM_ID:-XXXXXXXXXX}"
  _ensure_team_id "--target ios-build" || { add_result ios-build FAIL "bad GODOT_IOS_APP_STORE_TEAM_ID"; return; }

  # Plugin device .a: this artifact *is* the plugin under test, so rebuild when
  # missing or older than the sources (same contract as ensure_ios_device).
  local dev_a="$DEMO_DIR/$DEVICE_A_REL"
  if [ ! -f "$dev_a" ] || _plugin_source_newer_than "$dev_a"; then
    if [ $NO_BUILD -eq 1 ]; then add_result ios-build FAIL "device .a missing/stale and --no-build set: $dev_a"; return; fi
    _build_ios_lib "$dev_a" 'generic/platform=iOS' Debug-iphoneos ios_build \
      || { add_result ios-build FAIL "plugin .a build (see $WORK/ios_build_build.log)"; return; }
  fi

  # The exporting editor loads the extension's *macOS* dylib: without it
  # Godot 4.6 aborts during the first filesystem scan (NSBundle nil URL in
  # open_dynamic_library; 4.7 only logs the error). Build it like the macOS leg.
  ensure_macos || { add_result ios-build FAIL "macOS dylib for the exporting editor (see above)"; return; }

  local xcodeproj="$WORK/ios_export.xcodeproj"
  info "exporting iOS Xcode project → $xcodeproj"
  _export_ios_xcodeproj "$xcodeproj" "$WORK/ios_export.log" || {
    # On CI $WORK is gone with the runner, so the log must reach stdout.
    tail -40 "$WORK/ios_export.log"
    add_result ios-build FAIL "godot --export-release iOS (see $WORK/ios_export.log)"; return
  }

  local scheme; scheme="$(basename "$xcodeproj" .xcodeproj)"
  info "xcodebuild (generic/platform=iOS, unsigned)…"
  ( xcodebuild -project "$xcodeproj" -scheme "$scheme" \
      -configuration Debug -destination 'generic/platform=iOS' \
      -derivedDataPath "$WORK/ios_build_dd" \
      CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
      build >"$WORK/ios_xcbuild.log" 2>&1 ) || {
    warn "xcodebuild failed — tail of $WORK/ios_xcbuild.log:"
    tail -30 "$WORK/ios_xcbuild.log"
    add_result ios-build FAIL "xcodebuild (see $WORK/ios_xcbuild.log)"; return
  }
  [ -d "$(find "$WORK/ios_build_dd/Build/Products" -name '*.app' -path '*Debug-iphoneos*' -print -quit 2>/dev/null)" ] \
    || { add_result ios-build FAIL "xcodebuild succeeded but produced no .app"; return; }
  add_result ios-build PASS "built, not launched"
}

# ─── main ────────────────────────────────────────────────────────────────────
main() {
  case "$TARGET_SEL" in
    macos)      run_macos_combo;;
    ios)        run_ios_combo;;
    ios-build)  run_ios_build_combo;;
    ios-device) run_ios_device_combo;;
  esac

  # nothing ran? (guard so a future regression can't exit 0 with an empty table).
  if [ ${#RESULTS[@]} -eq 0 ]; then
    warn "no targets were run (check --target)"
    exit 1
  fi

  section "summary"
  printf "%-10s %-14s %s\n" "TARGET" "RESULT" "DETAIL"
  local r lbl st det color
  for r in "${RESULTS[@]}"; do
    IFS='|' read -r lbl st det <<< "$r"
    color="$COLOR_GRN"
    [ "$st" = "FAIL" ] && color="$COLOR_RED"
    [ "$st" = "PASS (soft)" ] && color="$COLOR_YLW"
    [ "$st" = "SKIP" ] && color="$COLOR_DIM"
    [ "$st" = "ENV/BLOCKED" ] && color="$COLOR_YLW"
    printf "%-10s ${color}%-14s${COLOR_RST} %s\n" "$lbl" "$st" "$det"
  done
  echo
  printf "%d passed (%d with soft validity notes), %d skipped, %d env-blocked, %d failed\n" \
    "$PASS" "$SOFT" "$SKIP" "$BLOCKED" "$FAIL"

  # A non-green run keeps its capture: the log *is* the diagnostic (which
  # marker is missing, what the device's StoreKit answered). RETAIN_LOGS=1
  # keeps $WORK through the EXIT trap while the processes the run booted
  # (godot, sim, device launcher) are still reaped (FOV-556 review item 2: a
  # red run must not leave a booted simulator running). Under --keep-running
  # cleanup skips teardown entirely, so $WORK survives without it and the
  # processes are deliberately left alive (FOV-1496).
  if [ $FAIL -gt 0 ]; then
    [ $KEEP -eq 0 ] && RETAIN_LOGS=1
    info "logs retained for this run at $WORK"
    exit 1
  fi
  # ENV/BLOCKED is a distinct exit code, not 0: the hard assertions were never
  # exercised, so a green "all clear" would be false confidence.
  if [ $BLOCKED -gt 0 ]; then
    warn "environment blocked — see the row(s) above; nothing about the plugin is implied by this result"
    if [ -n "$LOG" ]; then
      [ $KEEP -eq 0 ] && RETAIN_LOGS=1
      info "logs retained for this run at $WORK"
    fi
    exit 3
  fi
  if [ $SKIP -gt 0 ]; then
    info "no failures; $SKIP target(s) skipped (nothing to run on this host)"
    exit 0
  fi
  info "all green"
}

main "$@"
