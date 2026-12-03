#!/bin/bash
set -eu
cd "$(dirname "$0")"
game_libs="${CONTROL_GAME_LIBS:-$HOME/Library/Application Support/Steam/steamapps/common/Control/Game.app/Contents/MacOS}"
store_sources=()
if [[ "${CONTROL_STORE_BUILD:-0}" == 1 ]]; then store_sources+=(-DCONTROL_STORE_BUILD=1 store_resources.mm store_inventory.mm store_loans.mm store_areas.mm store_levitate.mm -framework GameSave); fi
xcrun clang++ -std=c++17 -O2 -arch arm64 -fobjc-arc -dynamiclib ${store_sources[@]+"${store_sources[@]}"} ControlMetalFX.mm global_reflections.mm film_grain.mm display_query.mm display_rate.mm display_cap.mm panel_mode.mm reflections.mm scene_inputs.mm interpolation.mm render_surface.mm hud_resolve.mm material_pass.mm menu_bridge.mm fps_counter.mm cheat_inventory.cpp cheat_preferences.mm borrowed_abilities.mm levitate_settings.mm mac_cheats.mm "$game_libs/rl.dylib" "$game_libs/coregame.dylib" "$game_libs/libsteam_api.dylib" "$game_libs/ui.dylib" "$game_libs/d3d.dylib" -framework IOKit -framework MetalFX -framework Metal -framework AppKit -framework QuartzCore -o "${CONTROL_MOD_OUTPUT:-ControlMetalFX.dylib}"
