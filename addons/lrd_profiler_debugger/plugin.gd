@tool
extends EditorPlugin
## Adds the [code]LRDProfilerDebugger[/code] autoload when the plugin is enabled and takes it away
## when it's disabled, so it only ships in builds while the plugin is on.

const AUTOLOAD_NAME := "LRDProfilerDebugger"
const AUTOLOAD_PATH := "res://addons/lrd_profiler_debugger/lrd_profiler_debugger.gd"


func _enable_plugin() -> void:
	if not ProjectSettings.has_setting("autoload/%s" % AUTOLOAD_NAME):
		add_autoload_singleton(AUTOLOAD_NAME, AUTOLOAD_PATH)


func _disable_plugin() -> void:
	if ProjectSettings.has_setting("autoload/%s" % AUTOLOAD_NAME):
		remove_autoload_singleton(AUTOLOAD_NAME)
