# Smoke testing

`scripts/smoke-test.sh` is the **integration-testing gate** a dev agent runs
before claiming "the plugin works." It boots `godot-purchase-demo` the way a
real game does — autoload instantiation → `shop.gd._ready()` → `register()` →
`initialize()` → `AppleAdapter` → StoreKit product-load round-trip — and
asserts from captured logs that the plugin **initialized, the Apple adapter
came up, and products loaded**.

It is the Godot counterpart of
[`../cordova-plugin-purchase/scripts/smoke-test.sh`](../../cordova-plugin-purchase/scripts/smoke-test.sh)
(FOV-468) and complements (does **not** replace) the headless API-surface test
`tests/test_iap_core.gd`.

## Quick start

```sh
# from godot-purchase-demo/, with the dylib built and a display available:
scripts/smoke-test.sh                  # macOS
scripts/smoke-test.sh --target macos   # explicit
scripts/smoke-test.sh --no-build       # reuse the already-built dylib
scripts/smoke-test.sh --timeout 45     # seconds to capture after launch
scripts/smoke-test.sh --help

# iOS physical device (P1-5): the only route that reaches hard #4 today
GODOT_IOS_APP_STORE_TEAM_ID=XXXXXXXXXX scripts/smoke-test.sh --target ios-device
GODOT_IOS_APP_STORE_TEAM_ID=XXXXXXXXXX scripts/smoke-test.sh --target ios-device --no-build
```

Exit codes — `0` only if every selected target passed the **hard** assertions:

| Code | Meaning |
|---|---|
| `0` | all green (a `SKIP`ped target does not fail the run) |
| `1` | an assertion / build / launch failed — a regression candidate |
| `2` | usage error or a host precondition the target needs (precheck failures are reported as the target's result row — `ENV/BLOCKED`, exit `3` — not as process exit `2`; only CLI guards like an unknown `--target` exit `2`) |
| `3` | `ENV/BLOCKED` — the environment (no sandbox account, no products, signing, no device precheck tooling) could not be exercised. **Not** a plugin failure, and deliberately not `0` either: nothing about the plugin is implied by the result. |

## What it does

For `--target macos` the script:

1. **Host precheck** — `arm64` + `swift` + `godot` (4.7) on PATH, and
   `addons/godot-purchase/bin/libgodot-purchase.dylib` present. The dylib is
   gitignored; if absent the script builds it (`swift build` from the sibling
   `../godot-plugin-purchase`) and copies it into `bin/`. **No export templates
   are needed** — the gate uses `godot --path`, not `--export-release`.
2. **Launch** — runs `godot --path . --verbose` (non-headless) with
   `GOD_SMOKE_CATALOG=res://iap_catalog.smoke.tres`, so `shop.gd` registers the
   known-good sandbox catalog instead of the quickstart's `pro_unlock`.
   stdout/stderr go to a capture log under a temp dir.
3. **Capture** — sleeps `--timeout` seconds (default 30), then stops godot. If
   godot exits early (crash / dylib-load failure), it is reported as a launch
   failure instead of waiting out the window.

For `--target ios` the script:

1. **Host precheck** — `xcrun` + an iOS simulator runtime + the `$IOS_SIM_NAME`
   device + `GODOT_IOS_APP_STORE_TEAM_ID` (10 chars) + the plugin's sim `.a`
   (`addons/godot-purchase/bin/libgodot-purchase-sim.a`, gitignored; built if
   absent via `xcodebuild -destination 'generic/platform=iOS Simulator'` from
   the sibling `../godot-plugin-purchase`).
2. **Export** — rewrites the Team ID into a temp copy of `export_presets.cfg`,
   then `godot --headless --export-release iOS → .xcodeproj`. The scheme name
   is derived from the export path basename.
3. **Swap .a** — replaces the device `.a` (from P1-0/FOV-561, iOS-device arm64)
   in the exported project with the sim `.a`, so `xcodebuild` links
   sim-compatible plugin objects.
4. **Detect arch** — inspects the Godot iOS export template's simulator slice.
   Godot 4.7.stable ships x86_64-only sim code (GH-118161); on Apple Silicon
   (arm64-only sims) the flow fails with a clear message instead of a cryptic
   linker/install error.
5. **Build** — `xcodebuild -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' → .app`.
6. **Launch + capture** — boots `$IOS_SIM_NAME`, `simctl install/launch
   --console-pty`, injects `GOD_SMOKE_CATALOG` via `SIMCTL_CHILD_` (the runtime
   env the app reads at launch — export-time env doesn't reach the binary),
   captures both the unified log (`log stream`) and app stdout for `--timeout`
   seconds, then combines them for assertion.
7. **Assert** — same four marker groups as macOS.

For `--target ios-device` the script runs the physical-device flow (export →
device `xcodebuild` → `devicectl install/launch` → `idevicesyslog` capture) —
see [iOS physical-device leg](#ios-physical-device-leg-p1-5-fov-623) below. It
is the only target that reaches hard #4 today.

## What "pass" means

For each target, four **hard** assertions (any miss → FAIL, exit ≠ 0). #4 is
demoted to a non-failing note when `GOD_SMOKE_APPLE_VALIDITY=soft`.

| # | Assertion | Marker line | Catches |
|---|---|---|---|
| 1 | App launched + plugin ran | `[godot-purchase:boot] autoload ready` + `[godot-purchase:boot] initialize(platforms=[APPLE_APPSTORE])` | launch crash, broken/autoload-not-instantiated, dead `_ready()` |
| 1b | Reflection check ran (adapter constructed) | `[godot-purchase:adapter] reflection check( FAILED)?:` | the boot-time `VendoredProp` ↔ ClassDB check never ran (adapter not constructed), or reported a drift — `reflection check FAILED`, `property '<name>' missing on` and `did not convert to ` hard-fail the leg (FOV-622: this class of bug used to look like an empty store) |
| 2 | Apple adapter came up | `[godot-purchase:adapter] APPLE_APPSTORE ready` | adapter throw, `defaultPlatform()` mis-detect, StoreKit listener fail |
| 3 | Product-load round-trip completed | `[godot-purchase:adapter] products loaded: [<ids>]` | `request_products` never returned, vendor bridge broken |
| 4 | Known-good product resolved `valid` | `[godot-purchase:adapter] product=<id> valid` | wrong bundle id, product not in App Store Connect, sandbox unreachable |

On the device leg, `products loaded: []` with no plugin-side diagnostic is
classified `ENV/BLOCKED` (sandbox account / product availability / storefront)
rather than `FAIL`; a reflection-regression line (`reflection check FAILED`,
`property '<name>' missing on`, `did not convert to `) is never treated as
environment.

### Purchase-path markers (not asserted by the harness)

No automated leg buys anything, so the approve/finish path is covered manually
(FOV-623 validation). Run it with a window long enough for a StoreKit sheet, a
confirmation and (on a fresh account) a sign-in — the device leg SIGTERMs the
app when the window closes:

```sh
GODOT_IOS_APP_STORE_TEAM_ID=… scripts/smoke-test.sh --target ios-device --timeout 300 --keep-running
```

Tap the demo's button (it falls back to the first registered product the store
loaded, i.e. `one_token` under the smoke catalog — a consumable, so it leaves no
entitlement behind). On success the plugin prints:

```
[godot-purchase:adapter] transaction=<id> product=<ids> approved
[godot-purchase:adapter] transaction=<id> finished
```

Without these a successful purchase produced no output at all, i.e. a capture
identical to a run where nothing was bought. The demo's own
`[shop] Pro unlocked!` never fires: `shop.gd` gates it on
`IapTransaction.has_product()`, which is still a stub returning `false`.

Correctness rules (from the FOV-512 plan review):

- **#2 is success-path only.** The adapter emits `APPLE_APPSTORE ready` only on
  the success path of `handleProductsRequestCompleted` — never on the failure
  paths, which emit the **mutually exclusive** `load failed: status=<n>` /
  `… empty productIds` / `… malformed products response`. If `load failed` is
  present, the gate flags the adapter as not-ready rather than grepping for a
  `ready` that (correctly) won't be there.
- **#2 alone is not enough.** The gate requires #3 **and** #4 to consider the
  adapter truly up, not just a `ready` line.
- **#4 needs plugin validity logic.** `IapProduct.valid` is set in
  `buildIapProduct` for each StoreKit-resolved product; after the loop, every
  registered Apple id StoreKit did **not** return emits `product=<id> invalid`.
  So a wrong bundle id surfaces as `invalid`, not silence.

## Expected log lines (what success looks like)

The plugin emits `[godot-purchase:<category>]` INFO lines via `GD.print()`
(`:boot` = store/autoload level, `:adapter` = AppleAdapter level), matching the
existing `[godot-purchase:test]` / `[godot-purchase:error]` convention. A clean
macOS boot against the known-good sandbox products looks like:

```
[godot-purchase:boot] autoload ready
[godot-purchase:boot] register: 3 product(s)
[godot-purchase:boot] initialize(platforms=[APPLE_APPSTORE])
[godot-purchase:adapter] APPLE_APPSTORE initializing (productIds=[demo_weekly_basic, monthly_with_intro, one_token])
[godot-purchase:adapter] product=demo_weekly_basic valid
[godot-purchase:adapter] product=one_token valid
[godot-purchase:adapter] products loaded: [demo_weekly_basic, one_token]
[godot-purchase:adapter] APPLE_APPSTORE ready
```

`monthly_with_intro` is registered but treated as a **soft** product
(FOV-478 confirms it loads, not that it is hard-confirmed `valid`); if StoreKit
does not return it, it emits `product=monthly_with_intro invalid` (harmless).
The hard-#4 ids are `demo_weekly_basic` and `one_token`.

## Flags

| Flag | Default | Notes |
|---|---|---|
| `--target` | `macos` | `macos` (P0), `ios` (P1-3, simulator — upstream-blocked on GH-118161), `ios-build` (FOV-1975, compile + export + unsigned link only: no launch, no assertions, no Team ID needed), `ios-device` (P1-5, physical device), `android` (P2, `GooglePlayAdapter` + native-build path — errors as not-implemented). Named `--target` (not `--platform`) to avoid colliding with Godot's own `--platform` export flag. |
| `--no-build` | off | Reuse already-built artifacts: the dylib (`macos`), the sim/device plugin `.a` (`ios`/`ios-build`/`ios-device`), and — for `ios-device` — the `.app` from the previous run (no export, no `xcodebuild`). |
| `--keep-running` | off | Leave the app running after the capture window (don't kill it), and keep the capture log + temp dir for inspection. Per spec §8 — for poking the live app while iterating. On `ios-device` the syslog capture still stops at the window; only the app is left alive, together with the attached `devicectl … --console` launcher process — so this flag is for human-interactive use only (the next run's `--terminate-existing` clears the app). Applies to red runs too: nothing is torn down, whatever the result. |
| `--timeout` | `30` | Seconds to capture after launch before stopping godot. |

A non-green run always keeps its capture under the printed temp-dir path — the
log is the diagnostic (which marker is missing, what StoreKit answered). Without
`--keep-running`, the processes it started (godot, simulator, device launcher)
are still stopped; with it, they are left running too.

## Environment

| Variable | Default | Notes |
|---|---|---|
| `GOD_SMOKE_APPLE_VALIDITY` | `hard` | `soft` demotes #4 (known-good product `valid`) to a non-failing note. Use it when iterating offline or on CI, where the StoreKit sandbox fetch (`Product.products(for:)`) can intermittently return empty. The macOS leg can only ever be `PASS (soft)`: a `godot --path` run queries the editor binary's bundle id, never `cc.fovea.subsdemo`. |
| `GODOT` | `godot` | Path to the Godot binary. |
| `SWIFT` | `swift` | Path to the Swift binary (only used to build the dylib if missing). |
| `PLUGIN_DIR` | auto | Sibling plugin repo (used only to build the dylib if missing). Auto-probes both `../godot-plugin-purchase` (local) and `../godot-plugin-purchases` (the GitHub clone name); override if your checkout lives elsewhere. |
| `GODOT_IOS_APP_STORE_TEAM_ID` | _unset_ | 10-char Apple Team ID for the iOS export. **Required** for `--target ios` and `--target ios-device`; `--target ios-build` falls back to the placeholder (nothing is signed). `export_presets.cfg` ships a non-secret placeholder (`XXXXXXXXXX`); the harness rewrites it into a temp copy before `godot --export-release iOS`. The Team ID is a one-time per-machine secret — **never commit it**. |
| `IOS_SIM_NAME` | `iPhone 17` | iOS simulator device type to boot (`--target ios`). Matches CDV's `IOS_SIM_NAME` (FOV-468) so the Godot leg reuses the same sim the Cordova leg boots. Override if a different device type is installed. |
| `IOS_DEVICE` | _first connected_ | Device for `--target ios-device`, as a `devicectl` name, identifier or UDID. Set it when more than one device is plugged in; an unknown value reports `SKIP`. |
| `GOD_SMOKE_DEVICE_CACHE` | `<demo>/.smoke-ios-device` | `--target ios-device` build cache (exported `.xcodeproj` + `xcodebuild` products). Outside the temp dir on purpose so `--no-build` can reuse them. Gitignored. |
| `IDEVICESYSLOG` | `idevicesyslog` | Path to the `idevicesyslog` binary (brew `libimobiledevice`) — the marker channel for `--target ios-device`: Godot routes `print()` to os_log on iOS, so `devicectl … launch --console` shows only stderr and cannot carry the `[godot-purchase:*]` markers. A stale `idevicesyslog` connection silently drops messages — restart it when a capture comes back empty. See `/opt/shared/knowledge/iaptic/ios-device-testing.md`. |

`GOD_SMOKE_CATALOG` is set **by the script** (don't pass it yourself) to point
`shop.gd` at `iap_catalog.smoke.tres`.

## Why macOS runs must not be `--headless`

`IapStore.defaultPlatform()` returns `Platform.TEST` when
`DisplayServer.getName() == "headless"`. A headless macOS run therefore creates
**no `AppleAdapter`**, so markers #2/#3/#4 can never fire — a working tree would
false-red, and a broken-autoload run would fail for the wrong reason (headless,
not the break). The script **hard-refuses** `--headless` for `--target macos`:

```sh
$ scripts/smoke-test.sh --target macos --headless
✗ headless refused for --target macos: … Re-run without --headless — macOS runs
  require a display server.
```

This is a deliberate, documented guard, not a limitation to work around. The
headless API test `tests/test_iap_core.gd` covers the ClassDB/enum surface;
this harness covers the boot/adapter/StoreKit path and needs a display server
to do it.

## Sandbox & product config
The smoke catalog (`iap_catalog.smoke.tres`) registers the CDV known-good App
Store Connect products under bundle **`cc.fovea.subsdemo`** (set in
`project.godot`, FOV-478): `demo_weekly_basic` + `one_token` (hard-#4) and
`monthly_with_intro` (soft). These resolve `valid` against the App Store
sandbox **without** a signed-in account — product *metadata* loading is what
the gate checks; an account is only needed to actually purchase.

## iOS leg (P1)

The iOS leg reuses CDV's `iPhone 17` simulator and the known-good
`cc.fovea.subsdemo` App Store Connect sandbox, so the same StoreKit product
metadata the Cordova leg validates is what the Godot `AppleAdapter` resolves.

**Flow (P1-3, FOV-562):**

1. **Precheck** (`ensure_ios`) — `xcrun` + an iOS sim runtime + the
   `$IOS_SIM_NAME` device + `GODOT_IOS_APP_STORE_TEAM_ID` (10 chars) + the
   plugin's sim `.a` (`bin/libgodot-purchase-sim.a`, gitignored; built if
   absent via `xcodebuild -destination 'generic/platform=iOS Simulator'` from
   the sibling plugin repo, with `-skipPackagePluginValidation
   -skipMacroValidation` for the SwiftGodot code-generator plugin).
2. **Export** — rewrites the Team ID into a temp copy of `export_presets.cfg`
   (the real Team ID never lives in the repo), swaps it into the demo dir for
   the export, then `godot --headless --export-release iOS → .xcodeproj`, and
   restores the original `export_presets.cfg`.
3. **Swap .a** — replaces the device `.a` (P1-0/FOV-561, iOS-device arm64) in the
   exported project with the sim `.a`, so `xcodebuild` links sim-compatible
   plugin objects. The Godot template's `libgodot.a` xcframework handles the
   sim slice internally; only the plugin `.a` needs the swap.
4. **Detect arch** — inspects the Godot iOS export template's simulator slice.
   Godot 4.7.stable ships x86_64-only sim code (GH-118161, not fixed in stable);
   on Apple Silicon (arm64-only sims) the flow fails with a clear message
   instead of a cryptic linker/install error. When Godot ships an arm64 sim
   template, the harness will detect it and build/run natively.
5. **Build** — `xcodebuild -sdk iphonesimulator -destination
   'generic/platform=iOS Simulator' → .app`, with `ARCHS` set to match the
   template's sim arch.
6. **Launch + capture** — boots `$IOS_SIM_NAME` (if not already booted),
   `simctl install/launch --console-pty`, captures both the unified log
   (`log stream`) and app stdout for `--timeout` seconds, then combines them.
7. **Assert** — `assert_markers` against the same four marker groups as macOS.

**`export_presets.cfg`** (P1-2, done) ships `application/bundle_identifier =
   cc.fovea.subsdemo` and a non-secret `application/app_store_team_id`
   placeholder (`XXXXXXXXXX`). `application/export_project_only = true` so
   `godot --export-release iOS` stops at the `.xcodeproj` (Godot would otherwise
   run `xcodebuild archive`, which needs a real signing identity).
   `application/min_ios_version = 17.0` because the iOS static lib (P1-0)
   uses `SwiftGodotStatic` and the Swift runtime ships in the OS on iOS 17+.

**Team ID override.** Godot has no native env override for the team id (only
`GODOT_APPLE_PLATFORM_PROVISIONING_PROFILE_UUID_*` / `_PROFILE_SPECIFIER_*` are
env-overridable, per `editor_export_platform_apple_embedded.h`), so the
harness rewrites the placeholder in a temp copy of `export_presets.cfg` from
`GODOT_IOS_APP_STORE_TEAM_ID` before invoking `godot --export-release iOS`. The
real Team ID never lives in the repo.

```sh
$ GODOT_IOS_APP_STORE_TEAM_ID=XXXXXXXXXX scripts/smoke-test.sh --target ios

──── ios — export → xcodebuild → simctl launch + verify ────
› demo:    /path/to/godot-purchase-demo
› sim:     iPhone 17
› team id:  <set, 10 chars>
› iOS sim runtime present (iOS 17.5 iOS 18.2 iOS 18.6 iOS 26.2 iOS 26.4 )
› sim device: iPhone 17 (5A8D0857-…)
› sim .a missing (gitignored) — building from ../godot-plugin-purchase …
› sim .a built + copied to addons/godot-purchase/bin/libgodot-purchase-sim.a
› exporting iOS Xcode project → …/ios_export.xcodeproj
› swapped plugin .a → sim slice
› template sim arch: x86_64 (host: arm64)
! Godot's iOS template ships x86_64-only simulator code, but this host is
  arm64 — the iOS Simulator on Apple Silicon runs arm64 natively. Two unblock
  paths: (a) build Godot from source with arm64 sim support (GH-118161), or
  (b) install the Universal iOS Simulator runtime via
  `xcodebuild -downloadPlatform iOS -architectureVariant universal` and select
  the Rosetta Simulator destination.
ios        FAIL           build/launch (see …/ios_*.log)
```

If the iOS runtime is missing, install it via **Xcode → Settings → Platforms
→ iOS** (or `xcrun simctl runtime download/add <build>`); the precheck does
not attempt an automated install because the build number is non-deterministic.

> **Note on GH-118161.** The upstream issue is filed against Godot 4.6.2; the
> x86_64-only sim template in 4.7.stable is inferred from the official build
> scripts (the arm64-sim build is commented out), not asserted in the issue.
> Rosetta 2 *does* support x86_64 iOS sim apps as an opt-in "Rosetta
> Simulator" destination — not the default, which is the practical friction.

## iOS physical-device leg (P1-5, FOV-623)

`--target ios-device` is the route that reaches **hard #4**, and the one a
release check should use. It is the path the P1-4 spike verified end to end
(FOV-622), scripted:

1. **Precheck** (`ensure_ios_device`) — `xcrun devicectl` with a paired,
   connected device (Developer Mode on), `GODOT_IOS_APP_STORE_TEAM_ID`,
   `idevicesyslog`, the Godot iOS export template, and the **device** plugin
   `.a` (`addons/godot-purchase/bin/libgodot-purchase.a`, gitignored; built for
   `-destination 'generic/platform=iOS'` when missing *or older than the plugin
   source* — the `.a` is the plugin under test, so a stale one would validate
   code that is no longer in the tree). The simulator's `.a` is not used here.
2. **Export** — same Team-ID swap as the sim leg, into
   `.smoke-ios-device/ios_export.xcodeproj`.
3. **Build** — `xcodebuild -configuration Debug -destination
   'generic/platform=iOS' -derivedDataPath .smoke-ios-device/dd
   -allowProvisioningUpdates`. Debug is pinned (it is what the spike verified);
   the SIGTRAP/regression signal is configuration-independent, since `assert`
   survives `-O` and nothing sets `-Ounchecked`. `-allowProvisioningUpdates` is
   what puts a newly-plugged device's UDID into the team provisioning profile
   (one-time per device).
4. **Install + launch** — `xcrun devicectl device install app`, then
   `DEVICECTL_CHILD_GOD_SMOKE_CATALOG=res://iap_catalog.smoke.tres xcrun
   devicectl device process launch --device <id> --terminate-existing --console
   cc.fovea.subsdemo`. `DEVICECTL_CHILD_<VAR>` is the device analogue of
   `SIMCTL_CHILD_`: devicectl reads it from the calling environment and injects
   it into the app.
5. **Capture** — `idevicesyslog -u <udid>` (started *before* the launch) is the
   marker channel; the `--console` output carries only stderr (Swift traps,
   `App terminated due to signal N`). Both are concatenated for `assert_markers`.
6. **Assert** — the same four hard groups, hard #4 on `demo_weekly_basic` /
   `one_token`.

```sh
$ GODOT_IOS_APP_STORE_TEAM_ID=XXXXXXXXXX scripts/smoke-test.sh --target ios-device

──── ios-device — export → xcodebuild → devicectl install/launch + verify ────
› device:  <first connected>
› device: Fovea iPhone 13 (<device-udid>)
› exporting iOS Xcode project → …/.smoke-ios-device/ios_export.xcodeproj
› xcodebuild → .app (device arm64)…
› APP: dd/Build/Products/Debug-iphoneos/ios_export.app
› bundle: cc.fovea.subsdemo
› installing on <devicectl-identifier>…
› starting idevicesyslog capture (-u <device-udid>)…
› launched cc.fovea.subsdemo (GOD_SMOKE_CATALOG via DEVICECTL_CHILD_); capturing 30s (syslog + console)…
  ✓ app launched + plugin ran (autoload ready)
  ✓ plugin initialized
  ✓ product-load round-trip completed
  ✓ APPLE_APPSTORE adapter ready (success-path)
  • product 'demo_weekly_basic' resolved (valid)
  • product 'one_token' resolved (valid)
ios-device PASS
```

### Device preconditions (they bite silently)

- **Sandbox Apple ID signed in** (Settings → App Store → Sandbox Account). Without
  it `Product.products(for:)` returns an empty array and every id comes back
  `invalid`, which is the `ENV/BLOCKED` case below.
- **Screen awake/unlocked** — a locked device still reports a successful launch
  but the engine never boots, so no markers appear.
- **Developer Mode** on, device paired, and the store region matching the
  products' availability (the FOV-478 products are live in the FR and US
  storefronts).

### Environment drift vs. regression

A device run red for environmental reasons must not read as a plugin
regression, so the leg reports the state it is actually in (FOV-622 review M3):

| Result | When | Exit |
|---|---|---|
| `SKIP` | no paired+connected device matches `IOS_DEVICE` | `0` |
| `ENV/BLOCKED` | Team ID / export template / `idevicesyslog` / `python3` missing, `devicectl list devices` output unparseable, `--no-build` with no cached `.app`, xcodebuild signing/provisioning failure, `devicectl` install failure, the app produced no plugin output at all **and no engine error either** (locked/screen-off / never booted), or StoreKit answered **zero products** (no sandbox account / product state / storefront) | `3` |
| `FAIL` | a marker is missing while the app did boot, or the console shows a trap/signal, or the plugin `.a`/`xcodebuild` failed for a non-signing reason, or a plugin regression line is present: `reflection check FAILED` / `property '<name>' missing on` / `did not convert to` / the adapter's `warning: product with empty product_id dropped`, or the engine logged an extension-load error (`ERROR: Could not find base class …`) with no plugin output | `1` |

The zero-products case is the one that cost the P1-4 spike a detour: a device
whose StoreKit returns nothing looks *identical* to a plugin that drops every
product. The tiebreaker is the adapter's own stable diagnostic — it prints
`warning: product with empty product_id dropped (VendoredProp out of sync with
ClassDB?)` when it drops a product it **did** receive (`AppleAdapter.swift`) —
so an explicit drop is `FAIL` while an empty store answer is `ENV/BLOCKED`.
The same is true when the plugin produces no output but the engine logged an
extension-load error: the extension failing to load is a plugin failure, not
environment drift.

**Local/agent gate only.** `ios-device` is deliberately **not** in
`.github/workflows/smoke.yml`: GitHub-hosted macOS runners have no device. The
macOS soft leg remains the CI gate; the device leg is what a human or agent runs
before a release. The `ios-build` job in the same workflow (FOV-1975) runs
`--target ios-build` on PRs: it proves the iOS plugin `.a` compiles, the export
works and the app links, but never launches it.

## Offer-code redemption checks (manual, FOV-2766)

`smoke-test.sh` does not drive `redeem_code()`. `src/smoke_hooks.gd` does, when
`GOD_SMOKE_REDEEM=1` (calls `IapStore.redeem_code({})`) or `GOD_SMOKE_ORDER=1`
(orders the first loaded consumable) is set. It prints `[smoke:*]` lines for
every `approved` (with a per-transaction count, for the dedupe check),
`finished` and `error`, and mirrors them to `user://smoke-evidence.log`.

On macOS, run the **exported** app — a `godot --path` run uses the editor's
bundle id and loads no products:

```sh
godot --headless --path . --export-release "macOS" build/macos/demo.app
GOD_SMOKE_CATALOG=res://iap_catalog.smoke.tres GOD_SMOKE_REDEEM=1 \
  ./build/macos/demo.app/Contents/MacOS/godot-purchase-demo
# evidence: ~/Library/Application Support/Godot/app_userdata/godot-purchase-demo/smoke-evidence.log
```

On a device, pass the same variables as `DEVICECTL_CHILD_*` and pull the log with
`xcrun devicectl device copy from --domain-type appDataContainer
--domain-identifier cc.fovea.subsdemo --source Documents/smoke-evidence.log`.

Set only one of `GOD_SMOKE_ORDER` / `GOD_SMOKE_REDEEM` at a time: both hooks fire
on the same store-ready event, so the two sheets would collide.

A purchase or a redemption needs a signed-in sandbox account on the host; the
sheet asks for the password otherwise.

## Roadmap

- **P1 — iOS**: ~~build the iOS static `.a`, add `ios.*` to the `.gdextension`~~
  (P1-0, FOV-561, done), ~~export preset + sim precheck~~ (P1-2, FOV-563,
  done), ~~extend the harness: export → xcodebuild → simctl → assert~~ (P1-3,
  FOV-562, done, upstream-blocked), ~~verify the physical-device path~~ (P1-4,
  FOV-622, done), ~~extend the harness for `--target ios-device`~~ (P1-5,
  FOV-623, done — this section). **Remaining caveat:** hard #4 is reachable and
  green on a physical device, but the simulator leg stays blocked on
  Godot 4.7.stable's x86_64-only sim template (GH-118161).
- **P2 — Android** (gated on `GooglePlayAdapter` + a resolved native-build
  path): `godot --export-release Android → apk → adb install/launch →
  adb logcat -s Godot:*`, `assert_markers` for `--target android`.
- **P3 — CI**: macOS leg on a pinned `macos-15` (or `macos-26`) runner
  (the bare `macos-NN` label *is* the Apple-Silicon image; there is no
  `-arm64` suffix — `macos-15-arm64` is an invalid label, and `-intel` is
  x86_64) with `GOD_SMOKE_APPLE_VALIDITY=soft` (always-green = #1–#3); hard #4
  on a schedule / self-hosted host.
