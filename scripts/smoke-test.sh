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
#   scripts/smoke-test.sh                            # macOS (the only P0 target)
#   scripts/smoke-test.sh --target macos             # explicit
#   scripts/smoke-test.sh --target macos --no-build  # reuse the built dylib
#   scripts/smoke-test.sh --timeout 45               # seconds to capture after launch
#   scripts/smoke-test.sh --keep-running             # don't tear down at end
#   scripts/smoke-test.sh --target ios               # iOS sim precheck (P1-2;
#                                                     # export→xcodebuild→launch is P1-3)
#   GODOT_IOS_APP_STORE_TEAM_ID=XXXXXXXXXX scripts/smoke-test.sh --target ios
#   GOD_SMOKE_APPLE_VALIDITY=soft scripts/smoke-test.sh
#
# Exit code: 0 only if every selected target passed the hard assertions.
#
# Prerequisites (host precheck runs in the script):
#   - macOS on arm64 (the .gdextension ships macos.arm64 only).
#   - swift + godot (4.7) on PATH (override with SWIFT= / GODOT=).
#   - addons/godot-purchase/bin/libgodot-purchase.dylib present. It is
#     gitignored — if absent, the script builds it (swift build from
#     ../godot-plugin-purchase) and copies it into bin/. No export templates
#     are needed: the macOS gate uses `godot --path`, not `--export-release`.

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
# Known-good App Store Connect sandbox products under bundle cc.fovea.subsdemo
# (FOV-478; CDV goodid_for hard-asserts these for iOS). Hard-#4 requires at
# least one to resolve `valid`.
GOODIDS="demo_weekly_basic one_token"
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

TARGET_SEL="macos"
NO_BUILD=0
KEEP=0
CAPTURE_SECS=30
HEADLESS=0
APPLE_VALIDITY="${GOD_SMOKE_APPLE_VALIDITY:-hard}"

WORK="$(mktemp -d -t godot_smoke)"
GODOT_PID=""
LOG=""
GODOT_EXIT=0

# ─── cleanup trap ────────────────────────────────────────────────────────────
# On any exit (incl. SIGINT), stop a lingering godot and drop the temp dir —
# unless --keep-running was given.
cleanup() {
  [ $KEEP -eq 1 ] && return
  [ -n "$GODOT_PID" ] && kill "$GODOT_PID" 2>/dev/null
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
    -h|--help)      sed -n '2,48p' "$0"; exit 0;;
    *) echo "unknown arg: $1" >&2; exit 2;;
  esac
done

# validate selector values — an unknown/empty value must not silently select
# nothing and exit 0 (a false "all green").
validate_sel() {  # $1=value $2=label $3=allowed-regex
  [[ "$1" =~ $3 ]] || { echo "invalid $2: '$1' (expected: $3)" >&2; exit 2; }
}
validate_sel "$TARGET_SEL" "--target" '^(macos|ios|android)$'

# Headless trap (hard guard, spec §6.1 / §11 B2): defaultPlatform() returns
# Platform.TEST when DisplayServer.getName() == "headless" (IapStore.swift), so
# a headless macOS run creates NO AppleAdapter and markers #2/#3/#4 never fire —
# a working tree would false-red, and a broken-autoload run would fail for the
# wrong reason. macOS runs require a display server.
if [ "$TARGET_SEL" = "macos" ] && [ $HEADLESS -eq 1 ]; then
  die "headless refused for --target macos: a headless run selects Platform.TEST and never creates the Apple adapter (markers #2/#3/#4 can't fire). Re-run without --headless — macOS runs require a display server."
  exit 2
fi

# P0 ships the macOS-native gate. The iOS leg (P1) now runs the sim runtime
# precheck (ensure_ios) so a missing iOS runtime / Team ID surfaces before the
# export→xcodebuild→launch flow lands (P1-3, FOV-564). Android (P2) is gated on
# GooglePlayAdapter + a resolved native-build path and stays not-implemented.
if [ "$TARGET_SEL" = "android" ]; then
  die "--target android is not implemented yet (P2, gated on GooglePlayAdapter + a native-build path). Use --target macos."
  exit 2
fi

# results table
declare -a RESULTS=()
PASS=0; FAIL=0; SOFT=0

add_result() {  # $1=target $2=status [$3=detail]
  RESULTS+=("$1|$2|${3:-}")
  case "$2" in
    PASS) PASS=$((PASS+1));;
    "PASS (soft)") PASS=$((PASS+1)); SOFT=$((SOFT+1));;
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
    local built="$PLUGIN_DIR/.build/arm64-apple-macosx/debug/libgodot-purchase.dylib"
    [ -f "$built" ] || { warn "build produced no dylib at $built"; return 1; }
    mkdir -p "$(dirname "$dylib")"
    cp "$built" "$dylib" || { warn "failed to copy dylib into bin/"; return 1; }
    info "dylib built + copied to $DYLIB_REL"
  fi
  return 0
}

# ─── iOS precheck (P1-2, FOV-563) ────────────────────────────────────────────
# Verifies the host has everything the iOS export→xcodebuild→simctl flow (P1-3)
# needs, BEFORE that flow is wired in: xcode/simctl, an iOS simulator runtime,
# the target sim device (reusing CDV's IOS_SIM_NAME), and a Team ID for export.
# Returns 0 if all present; 1 (with a pointed warn) if any is missing, so the
# caller fails at the precheck rather than deep inside xcodebuild.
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
  info "sim device: $IOS_SIM_NAME ($sim_udid)"

  # Team ID for export — export_presets.cfg ships a non-secret placeholder;
  # ensure_ios does NOT rewrite it here (the export step, P1-3, will). We only
  # check the env is set so the precheck fails early instead of at export time.
  if [ -z "$IOS_TEAM_ID" ]; then
    warn "GODOT_IOS_APP_STORE_TEAM_ID not set — export_presets.cfg has a non-secret placeholder; set your 10-char Apple Team ID in the env before --target ios (never commit it)"
    return 1
  fi
  if [ ${#IOS_TEAM_ID} -ne 10 ]; then
    warn "GODOT_IOS_APP_STORE_TEAM_ID is '${#IOS_TEAM_ID}' chars, expected 10 — Apple Team IDs are a 10-character string"
    return 1
  fi
  return 0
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

# ─── iOS target (P1-2 precheck only; full flow is P1-3, FOV-564) ──────────────
# P1-2 ships the sim runtime precheck (ensure_ios) + the iOS export preset.
# The export→xcodebuild -sdk iphonesimulator → simctl install/launch →
# assert_markers chain is P1-3 and is not wired here, so an iOS run currently
# FAILs with "not implemented" even when the precheck passes — it must not
# exit 0 false-green against a gate that hasn't run the boot markers.
run_ios_combo() {
  section "ios — sim precheck (export→xcodebuild→launch flow is P1-3)"
  info "sim:      $IOS_SIM_NAME"
  if [ -n "$IOS_TEAM_ID" ]; then info "team id:  <set, ${#IOS_TEAM_ID} chars>"; else info "team id:  <GODOT_IOS_APP_STORE_TEAM_ID not set>"; fi
  ensure_ios || { add_result ios FAIL "host precondition (sim runtime / device / Team ID)"; return; }
  add_result ios FAIL "export→xcodebuild→simctl launch not implemented (P1-3, FOV-564)"
  info "precheck passed; the boot/launch/assert flow lands in P1-3"
}

# ─── main ────────────────────────────────────────────────────────────────────
main() {
  case "$TARGET_SEL" in
    macos) run_macos_combo;;
    ios)   run_ios_combo;;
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
    printf "%-10s ${color}%-14s${COLOR_RST} %s\n" "$lbl" "$st" "$det"
  done
  echo
  printf "%d passed (%d with soft validity notes), %d failed\n" "$PASS" "$SOFT" "$FAIL"

  [ $KEEP -eq 1 ] && info "kept running (--keep-running); logs in $WORK"
  [ $FAIL -eq 0 ] || { info "logs retained for this run at $WORK (re-run without --keep-running to auto-clean)"; exit 1; }
  info "all green"
}

main "$@"
