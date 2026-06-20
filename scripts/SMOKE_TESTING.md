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
scripts/smoke-test.sh                  # macOS (the only P0 target)
scripts/smoke-test.sh --target macos   # explicit
scripts/smoke-test.sh --no-build       # reuse the already-built dylib
scripts/smoke-test.sh --timeout 45     # seconds to capture after launch
scripts/smoke-test.sh --help
```

Exit code is `0` only if every selected target passed the **hard** assertions.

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
4. **Assert** — greps the capture log for the four marker groups below.

## What "pass" means

For each target, four **hard** assertions (any miss → FAIL, exit ≠ 0). #4 is
demoted to a non-failing note when `GOD_SMOKE_APPLE_VALIDITY=soft`.

| # | Assertion | Marker line | Catches |
|---|---|---|---|
| 1 | App launched + plugin ran | `[godot-purchase:boot] autoload ready` + `[godot-purchase:boot] initialize(platforms=[APPLE_APPSTORE])` | launch crash, broken/autoload-not-instantiated, dead `_ready()` |
| 2 | Apple adapter came up | `[godot-purchase:adapter] APPLE_APPSTORE ready` | adapter throw, `defaultPlatform()` mis-detect, StoreKit listener fail |
| 3 | Product-load round-trip completed | `[godot-purchase:adapter] products loaded: [<ids>]` | `request_products` never returned, vendor bridge broken |
| 4 | Known-good product resolved `valid` | `[godot-purchase:adapter] product=<id> valid` | wrong bundle id, product not in App Store Connect, sandbox unreachable |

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
| `--target` | `macos` | `macos` only in P0. `ios` (P1, Godot ≥ 4.7 dev3/RC) and `android` (P2, `GooglePlayAdapter` + native-build path) error as not-implemented. Named `--target` (not `--platform`) to avoid colliding with Godot's own `--platform` export flag. |
| `--no-build` | off | Reuse the already-built dylib; don't `swift build` if it is missing. |
| `--keep-running` | off | Leave godot running after the capture window (don't kill it), and keep the capture log + temp dir for inspection. Per spec §8 — for poking the live app while iterating. |
| `--timeout` | `30` | Seconds to capture after launch before stopping godot. |

## Environment

| Variable | Default | Notes |
|---|---|---|
| `GOD_SMOKE_APPLE_VALIDITY` | `hard` | `soft` demotes #4 (known-good product `valid`) to a non-failing note. Use it when iterating offline or on CI, where the StoreKit sandbox fetch (`Product.products(for:)`) can intermittently return empty. |
| `GODOT` | `godot` | Path to the Godot binary. |
| `SWIFT` | `swift` | Path to the Swift binary (only used to build the dylib if missing). |
| `PLUGIN_DIR` | auto | Sibling plugin repo (used only to build the dylib if missing). Auto-probes both `../godot-plugin-purchase` (local) and `../godot-plugin-purchases` (the GitHub clone name); override if your checkout lives elsewhere. |
| `GODOT_IOS_APP_STORE_TEAM_ID` | _unset_ | 10-char Apple Team ID for the iOS export. **Required** for `--target ios`. `export_presets.cfg` ships a non-secret placeholder (`XXXXXXXXXX`); the harness rewrites it into a temp copy before `godot --export-release iOS`. The Team ID is a one-time per-machine secret — **never commit it**. |
| `IOS_SIM_NAME` | `iPhone 17` | iOS simulator device type to boot. Matches CDV's `IOS_SIM_NAME` (FOV-468) so the Godot leg reuses the same sim the Cordova leg boots. Override if a different device type is installed. |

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
sandbox **without** a signed-in account — product *metadata* loading is what the
gate checks; an account is only needed to actually purchase.

## iOS leg (P1)

The iOS leg reuses CDV's `iPhone 17` simulator and the known-good
`cc.fovea.subsdemo` App Store Connect sandbox, so the same StoreKit product
metadata the Cordova leg validates is what the Godot `AppleAdapter` resolves.

**P1-2 (done, FOV-563)** ships the two prerequisites the rest of P1 needs:

1. **`export_presets.cfg`** — an iOS preset with `application/bundle_identifier
   = cc.fovea.subsdemo` and a non-secret `application/app_store_team_id`
   placeholder (`XXXXXXXXXX`). `application/export_project_only = true` so
   `godot --export-release iOS` stops at the `.xcodeproj` (Godot would
   otherwise run `xcodebuild archive`, which needs a real signing identity);
   the `xcodebuild -sdk iphonesimulator` hop is owned by the harness (P1-3).
   `application/min_ios_version = 17.0` because the iOS static lib (P1-0,
   FOV-561) uses `SwiftGodotStatic` and the Swift runtime ships in the OS on
   iOS 17+. The project also sets
   `rendering/textures/vram_compression/import_etc2_astc = true` (iOS export
   rejects a project whose textures aren't ETC2/ASTC-importable — Godot's
   `has_valid_project_configuration` fails otherwise).
2. **Sim runtime precheck** — `ensure_ios` verifies `xcrun`, an iOS simulator
   runtime, the `$IOS_SIM_NAME` device, and `GODOT_IOS_APP_STORE_TEAM_ID` (10
   chars) before any export. `--target ios` runs the precheck and then reports
   the export→xcodebuild→launch flow as not-yet-implemented (P1-3), so an iOS
   run fails non-zero rather than false-greening against a gate that hasn't
   run the boot markers.

**Team ID override.** Godot has no native env override for the team id (only
`GODOT_APPLE_PLATFORM_PROVISIONING_PROFILE_UUID_*` / `_PROFILE_SPECIFIER_*` are
env-overridable, per `editor_export_platform_apple_embedded.h`), so the
harness rewrites the placeholder in a temp copy of `export_presets.cfg` from
`GODOT_IOS_APP_STORE_TEAM_ID` before invoking `godot --export-release iOS`. The
real Team ID never lives in the repo.

```sh
$ GODOT_IOS_APP_STORE_TEAM_ID=XXXXXXXXXX scripts/smoke-test.sh --target ios

──── ios — sim precheck (export→xcodebuild→launch flow is P1-3) ────
› sim:      iPhone 17
› team id:  <set, 10 chars>
› iOS sim runtime present (iOS 17.5 iOS 18.2 iOS 18.6 iOS 26.2 iOS 26.4 )
› sim device: iPhone 17 (5A8D0857-…)
› precheck passed; the boot/launch/assert flow lands in P1-3
ios        FAIL           export→xcodebuild→simctl launch not implemented (P1-3, FOV-564)
```

If the iOS runtime is missing, install it via **Xcode → Settings → Platforms
→ iOS** (or `xcrun simctl runtime download/add <build>`); the precheck does
not attempt an automated install because the build number is non-deterministic.

## Roadmap

- **P1 — iOS** (gated on Godot ≥ 4.7 dev3/RC): ~~build the iOS static `.a`, add
  `ios.*` to the `.gdextension`~~ (P1-0, FOV-561, done), ~~export preset +
  sim precheck~~ (P1-2, FOV-563, done); **remaining: export →
  `xcodebuild -sdk iphonesimulator` → `simctl install/launch`, capture
  unified log + stdout, `assert_markers` for `--target ios`** (P1-3, FOV-564).
- **P2 — Android** (gated on `GooglePlayAdapter` + a resolved native-build
  path): `godot --export-release Android → apk → adb install/launch →
  adb logcat -s Godot:*`, `assert_markers` for `--target android`.
- **P3 — CI**: macOS leg on a pinned `macos-15` (or `macos-26`) runner
  (the bare `macos-NN` label *is* the Apple-Silicon image; there is no
  `-arm64` suffix — `macos-15-arm64` is an invalid label, and `-intel` is
  x86_64) with `GOD_SMOKE_APPLE_VALIDITY=soft` (always-green = #1–#3); hard #4
  on a schedule / self-hosted host.
