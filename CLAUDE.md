# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

Demo/test app for the **godot-iaptic-plugin** (in-app purchases plugin, in `../godot-plugin-purchase`). The game itself is a Godot 4.2 puzzle (GDScript, mobile renderer) where players drag and rotate pieces onto a grid board to match a target pattern. The viewport is 700x1200 in portrait orientation.

The plugin is a Swift GDExtension exposing StoreKit 2 + iaptic validation to GDScript — see its own CLAUDE.md for build/architecture details.

## Running

Open `project.godot` in Godot 4.2+ Editor and press F5 (or Play). No build system or package manager — all dependencies are built-in Godot.

## Architecture

**Scene flow:** `main.tscn` (menu with play button) → `gameScreen.tscn` (gameplay). Navigation uses `get_tree().change_scene_to_file()`.

**Game screen (`gameScreen.gd`)** orchestrates everything:
- Owns `Board`, `Pattern`, and a `pieces` container (Node2D)
- Listens to piece signals (`piece_position_changed`, `piece_mouse_released`, `piece_removed_from_board`) to coordinate board placement
- Pieces are instantiated in code (not in the scene tree), then connected to signals

**Piece system** — inheritance hierarchy, all extend `Piece` (base class in `pieces/piece.gd`):
- `Piece` — handles drag/drop, rotation, signal emission, z-index management. Distinguishes tap (rotate) from drag via distance threshold
- `Domino` — two-cell horizontal piece with two block types. Builds its sprite and collision shape in `_ready()` from `config.gd` parameters
- `Monomino` — single-cell piece
- `L3Shape` — L-shaped piece (4 cells)

Each piece subclass must override: `is_mouse_inside_piece()`, `get_potential_overlapping_points()`, `place_at()`, `get_points_to_place()`

**Board (`board.gd` + `boardTileMap.gd`)** — `Board` is a facade over its child `TileMap`. The TileMap tracks cell state in a `dic` dictionary (keyed by stringified Vector2, value has `block` field). Key operations: overlap detection, piece placement, removal, and win-condition check (`check_if_done` compares `dic` against level data).

**Pattern (`pattern.gd` + `patternTileMap.gd`)** — displays the target layout. Maps block type names to tile atlas IDs (`"lock": 6, "home": 4`).

**Config (`config.gd`)** — static data: `block_parameters` (texture paths + scales per block type) and `levels` (dictionary of cell positions → block assignments). Levels use stringified Vector2 keys like `"(0, 1)"`.

## Conventions

- GDScript with Godot 4.2 API (typed variables, `class_name`, `@onready`, signal syntax)
- Pieces build their visual and collision nodes procedurally in `_ready()` rather than in the scene editor
- Board grid is 3x4 (`horizontalSize` x `verticalSize`)
- Block types are string identifiers (`"lock"`, `"home"`) mapped to textures in both `config.gd` and `patternTileMap.gd`

## Lessons

See [`../lessons/`](../lessons/) directory for shared accumulated knowledge.
