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

If the known-good ids change, update `GOODIDS` in `scripts/smoke-test.sh`.

## Roadmap

- **P1 — iOS** (gated on Godot ≥ 4.7 dev3/RC): build the iOS static `.a`, add
  `ios.*` to the `.gdextension`, export → `xcodebuild -sdk iphonesimulator` →
  `simctl install/launch`, capture unified log + stdout, `assert_markers` for
  `--target ios`.
- **P2 — Android** (gated on `GooglePlayAdapter` + a resolved native-build
  path): `godot --export-release Android → apk → adb install/launch →
  adb logcat -s Godot:*`, `assert_markers` for `--target android`.
- **P3 — CI**: macOS leg on a pinned `macos-15` (or `macos-26`) runner
  (the bare `macos-NN` label *is* the Apple-Silicon image; there is no
  `-arm64` suffix — `macos-15-arm64` is an invalid label, and `-intel` is
  x86_64) with `GOD_SMOKE_APPLE_VALIDITY=soft` (always-green = #1–#3); hard #4
  on a schedule / self-hosted host.
