---
name: latex-workbench
description: Control the local LaTeX Workbench macOS app through its MCP tools. Use for live editor changes, project files, compilation and PDF export, source/PDF navigation, editor settings, shortcuts, packages or Symbols in Workbench.
---

Use the `latex-workbench` MCP tools for app operations. They act on the running editor, including unsaved human edits. For visual layout review, use live screenshots as well.

## Work on the current project

- Start with `get_state`. Use its `session_id` for project tools; refresh after a project switch. Open another project only when that is part of the user's request.
- Use `list_files` and `read_file` rather than assuming disk matches the editor. `read_file` returns the live buffer if the file is open.
- Pass the returned `sha256` as `expected_sha256` to `apply_edit`. Edit offsets and lengths count **UTF-16 code units** in the original text, like JavaScript string indexes. Python character indexes can differ. Apply non-overlapping edits in one call.
- Normal autosave still runs after an agent edit, even with Auto compilation off. `save_file` explicitly saves the current buffer. A disk conflict returns an error without a dialog; reconcile the human and disk edits rather than forcing a save.
- `CONTENT_CONFLICT` or `SESSION_CHANGED` means read again before deciding on the next edit. After a timeout, inspect state before retrying a write; an accepted operation may still be running.

## Compile and inspect

- Respect the current compiler in `get_state.engine`; `engines` lists available choices. Builds do not download packages. If `missing_packages` is returned, report it and use the app’s Install workflow rather than silently replacing the compiler.
- `compile` waits and returns `success`, timing and structured file/line diagnostics. A failed build can return `success: false` without an MCP tool error. Use `get_build_log` for details, then correct source within the user's scope.
- `export_pdf` builds pending edits when needed and returns the actual saved path beside the main `.tex`. Do not infer its destination from a previous build path.
- `get_pdf_text` reads the displayed PDF; check `get_state.pdf_current` because a failed build preserves the last successful PDF.
- `jump_to_pdf` uses one-based source line/column and returns a page and coordinates. `jump_to_source` accepts one-based page and PDF points from the media box's bottom-left. Mappings can resolve generated text or math to a containing source line.
- `rename_file`, `duplicate_file`, `get_file_info` and `set_main_document` use app operations. A rename does not rewrite `\input`, `\include` or image references; update relevant references when the user asks for a complete rename. Renaming an exported PDF does not rename its source.
- Project file tools reject traversal, symlinks escaping the project, and internal `.workbench` paths. The plugin does not grant blanket permission for unrelated files or actions.

## Settings, commands, packages and Symbols

- `get_settings` returns saved values, valid font/theme/engine choices and `settings_sha256`. Use that hash with a nonempty `set_settings` patch; refresh after `SETTINGS_CONFLICT`. Editor appearance, package reading size, shortcuts and the default compiler are app-wide; `project_engine` is specific to the open project. Changing the default does not replace an existing project's choice. Font changes affect source display, not PDF typography.
- `list_shortcuts` lists IDs and current/default bindings. `set_shortcut` uses the settings hash and checks conflicts. Keys are lowercase ASCII (Enter is a carriage return, JSON escape `\r`), modifiers are `command`, `control`, `option`, `shift`. An empty key and empty modifiers clear a binding. `reset_to_default` resets one command, or `command: "all"` resets all. Defaults are Command-B bold, Command-I italic, Command-/ comments and Command-Enter compile; Command-S still saves.
- `execute_latex_command` applies a command ID to an explicit `{start_utf16, length_utf16}` selection in the **currently open .tex buffer**, guarded by `expected_sha256` from `read_file`. It supports Undo and normal autosave. Open the intended file first; do not infer a selection from an older cursor position. Use the separate `compile` tool for compilation.
- `search_packages` and `get_package` read the bundled catalog offline, including descriptions, imports and installed files. They do not download or install. Missing packages still use the app's Install workflow.
- `search_symbols` returns stable symbol IDs, commands, math/text modes and required import lines. `recognize_symbol` ranks x/y stroke arrays locally (top-left origin, y increases downward); distances are not probabilities and results are approximate. It does not change the user's drawing or source.
- `insert_symbol` uses a returned `symbol_id`, the live source hash and an explicit UTF-16 selection. `automatic` shares the native context handling; `command_only` and `inline_math` are explicit alternatives. Required packages are never silently inserted or installed. Review the returned imports separately.
- `activate_view` switches Editor, Packages, Symbols or Settings; Settings panes are `compilation`, `editor`, `shortcuts`. `get_state` reports the current activity view and Settings visibility/pane. Images and PDFs opened with `open_file` appear in the app's preview pane.

## If the MCP tools are not loaded in this chat

Use [scripts/workbench.sh](scripts/workbench.sh), a deterministic MCP client for the installed app. Run it with `get_state` first. For other tools, supply the JSON arguments on stdin, preferably from a temporary file to preserve source text and quoting:

```sh
/path/to/this/skill/scripts/workbench.sh read_file < /private/tmp/workbench-request.json
```

`--list` discovers the installed MCP tool schemas. The updated app is at `~/Applications/LaTeX Workbench.app`; the client starts it when necessary. This requires Node.js on the same Mac. If the app/bridge is unavailable, report that specific failure instead of silently switching to a different compiler or assuming a build succeeded.
