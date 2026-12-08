# Adapted from GodotGooglePlayBilling 3.3.0's export_plugin.gd (MIT, Godot Engine
# contributors) — see godot-plugin-purchase/Vendor/GodotGooglePlayBilling/UPSTREAM.md.
# Ships our Kotlin billing AAR with Android exports and adds the Play Billing
# library as a Gradle dependency (never bundled). The plugin must be enabled in
# Project Settings → Plugins, or Android exports get neither.
@tool
extends EditorPlugin

var export_plugin: GodotPurchaseAndroidExportPlugin

func _enter_tree():
	export_plugin = GodotPurchaseAndroidExportPlugin.new()
	add_export_plugin(export_plugin)

func _exit_tree():
	remove_export_plugin(export_plugin)
	export_plugin = null


class GodotPurchaseAndroidExportPlugin extends EditorExportPlugin:
	const _AAR_NAME = "IapticGooglePlayBilling"
	const _BILLING = "com.android.billingclient:billing-ktx:9.1.0"

	func _supports_platform(platform):
		return platform is EditorExportPlatformAndroid

	func _get_android_libraries(platform, debug):
		var build := "debug" if debug else "release"
		return PackedStringArray(["godot-purchase/bin/android/%s-%s.aar" % [_AAR_NAME, build]])

	func _get_android_dependencies(platform, debug):
		return PackedStringArray([_BILLING])

	func _get_name():
		return "godot-purchase"
