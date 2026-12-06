---
name: bivio
description: Control the local Bivio macOS app through its MCP tools. Use for live editor changes, project files, compilation and PDF export, source/PDF navigation, editor settings, shortcuts, packages or Symbols in Bivio.
---

Use the `bivio` MCP tools for app operations. They act on the running editor, including unsaved human edits. For visual layout review, use live screenshots as well.

## Work on the current project

- Start with `get_state`. Use its `session_id` for project tools; refresh after a project switch. Open another project only when that is part of the user's request.
- Use `list_files` and `read_file` rather than assuming disk matches the editor. `read_file` returns the live buffer if the file is open.
- Pass the returned `sha256` as `expected_sha256` to `apply_edit`. Edit offsets and lengths count **UTF-16 code units** in the original text, like JavaScript string indexes. Python character indexes can differ. Apply non-overlapping edits in one call.
- Normal autosave still runs after an agent edit, even with Auto compilation off. `save_file` explicitly saves the current buffer. A disk conflict returns an error without a dialog; reconcile the human and disk edits rather than forcing a save.
- `CONTENT_CONFLICT` or `SESSION_CHANGED` means read again before deciding on the next edit. After a timeout, inspect state before retrying a write; an accepted operation may still be running.

## Compile and inspect

- Respect the current compiler in `get_state.engine`; `engines` lists available choices. Builds do not download packages. If `missing_packages` is returned, report it and use the app’s Install workflow rather than silently replacing the compiler.
- `compile` waits and returns `success`, timing, `summary`, `suggestion` and structured diagnostics. A failed build can return `success: false` without an MCP tool error. Explain the summary and suggested next step, then use `get_build_log` when the underlying details are needed; correct source only within the user's scope.
- Each issue has `severity` (`error` or `warning`). Warnings can accompany a successful PDF; an unlocated diagnostic has an empty `file` and line zero. Do not invent a source location or treat a warning as a failed build. Reported locations may follow the actual mistake; included-file names can omit `.tex`.
- `failure` can identify `compiler`, `timeout`, `launch`, `missingPDF` or `invalidPDF`; it is null when no category is supplied, so inspect `success` and `cancelled` as well. A zero compiler exit status is insufficient when PDF output is missing or unreadable. Cancellation is separate from a timeout or source error.
- Build feedback includes captured compiler output and the final TeX transcript, which can contain warnings absent from stdout. `get_build_log` returns the saved log (subject to the app's response-size limit). Keep unknown failures grounded in the original messages rather than guessing a cause. `get_state.last_build` contains the same feedback fields.
- `export_pdf` builds pending edits when needed and returns the actual saved path beside the main `.tex`. Do not infer its destination from a previous build path.
- `get_pdf_text` reads the displayed PDF; check `get_state.pdf_current` because a failed build preserves the last successful PDF.
- `jump_to_pdf` uses one-based source line/column and returns a page and coordinates. `jump_to_source` accepts one-based page and PDF points from the media box's bottom-left. Mappings can resolve generated text or math to a containing source line.
- `rename_file`, `duplicate_file`, `get_file_info` and `set_main_document` use app operations. A rename does not rewrite `\input`, `\include` or image references; update relevant references when the user asks for a complete rename. Renaming an exported PDF does not rename its source.
- Project file tools reject traversal, symlinks escaping the project, and internal `.bivio` paths. The plugin does not grant blanket permission for unrelated files or actions.

## Settings, commands, packages and Symbols

- `get_settings` returns saved values, valid font/theme/engine choices and `settings_sha256`. Use that hash with a nonempty `set_settings` patch; refresh after `SETTINGS_CONFLICT`. Editor appearance, package reading size, shortcuts and the default compiler are app-wide; `project_engine` is specific to the open project. Changing the default does not replace an existing project's choice. Font changes affect source display, not PDF typography.
- `list_shortcuts` lists IDs and current/default bindings. `set_shortcut` uses the settings hash and checks conflicts. Keys are lowercase ASCII (Enter is a carriage return, JSON escape `\r`), modifiers are `command`, `control`, `option`, `shift`. An empty key and empty modifiers clear a binding. `reset_to_default` resets one command, or `command: "all"` resets all. Defaults are Command-B bold, Command-I italic, Command-/ comments and Command-Enter compile; Command-S still saves.
- `execute_latex_command` applies a command ID to an explicit `{start_utf16, length_utf16}` selection in the **currently open .tex buffer**, guarded by `expected_sha256` from `read_file`. It supports Undo and normal autosave. Open the intended file first; do not infer a selection from an older cursor position. Use the separate `compile` tool for compilation.
- `search_packages` and `get_package` read the bundled catalog offline, including descriptions, imports and installed files. They do not download or install. Missing packages still use the app's Install workflow.
- `search_symbols` returns stable symbol IDs, commands, math/text modes and required import lines. `recognize_symbol` ranks x/y stroke arrays locally (top-left origin, y increases downward); distances are not probabilities and results are approximate. It does not change the user's drawing or source.
- `insert_symbol` uses a returned `symbol_id`, the live source hash and an explicit UTF-16 selection. `automatic` shares the native context handling; `command_only` and `inline_math` are explicit alternatives. Required packages are never silently inserted or installed. Review the returned imports separately.
- `activate_view` switches Editor, Packages, Symbols or Settings; Settings panes are `compilation`, `editor`, `shortcuts`. `get_state` reports the current activity view and Settings visibility/pane. Images and PDFs opened with `open_file` appear in the app's preview pane.

## LaTeX-aware spelling

The source editor automatically checks prose with macOS spelling dictionaries; automatic correction is off. Headings and formatted prose remain checkable. Common command names, math, comments, citation/reference keys, paths, URLs, macro definitions and code/verbatim environments are excluded. The filter does not interpret arbitrary custom macros or TeX category-code changes. A successful compile does not establish correct spelling.

There is no dedicated MCP spelling tool, spelling-results field or spelling preference in `set_settings`. Underlines, suggestions, Ignore/Learn Spelling and the checking toggle use the native editor context menu. Use a screenshot/native inspection for claims about underlines; do not infer them from `compile` or `get_state`. Native checking can leave the word under the caret unmarked until editing moves away. If proofreading through MCP, read the live source and respect its LaTeX structure; apply any authorized corrections with the usual source hash, UTF-16 offsets and Undo workflow.

## Preview and sidebar controls

Compilation is in the macOS Build menu; export is File → Export PDF. View contains zoom, fit, Build Log and Show Page Number. The page badge is off by default, floats inside the preview when enabled, and never modifies exported PDFs. Use `set_options` with `pdf_zoom: "fit"` or a numeric scale from 0.25 to 4, and `build_log` for panel visibility. `get_state` reports `pdf_zoom`, `pdf_fit`, `build_log_visible` and `show_page_number`. Set the saved `show_page_number` preference through the hash-guarded `set_settings` patch.

File → New File/New Folder uses inline naming in the selected sidebar folder; Return creates and Escape cancels. Outline is collapsible. The main document has a right-aligned star; use `set_main_document` to change it. Folder UI rows are separate from `list_files`, which continues to return project files. Folder creation and Outline disclosure remain UI operations.

## If the MCP tools are not loaded in this chat

Use [scripts/bivio.sh](scripts/bivio.sh), a deterministic MCP client for the installed app. Run it with `get_state` first. For other tools, supply the JSON arguments on stdin, preferably from a temporary file to preserve source text and quoting:

```sh
/path/to/this/skill/scripts/bivio.sh read_file < /private/tmp/bivio-request.json
```

`--list` discovers the installed MCP tool schemas. The updated app is at `~/Applications/Bivio.app`; the client starts it when necessary. This requires Node.js on the same Mac. If the app/bridge is unavailable, report that specific failure instead of silently switching to a different compiler or assuming a build succeeded.

## Reconstruct a PDF as editable LaTeX

Use `import_pdf` with an absolute local `pdf_path` and a new absolute `project_path` whose parent exists. No existing destination is overwritten. The original PDF is read only. The offline PDFium helper runs in an isolated sandbox and produces `main.tex`, extracted image assets, editable TikZ and `import-report.json`. The project uses the built-in XeLaTeX compiler; compile and inspect its output with the normal tools. Packages are never downloaded during import.

Read `report` and `warnings`: PDF reconstruction is approximate, particularly for math, complex layouts, gradients, clipping and rotated images. Pages without a text layer use native Apple Vision OCR when recognition succeeds. Review OCR spelling, reading order, math and font sizes. Full-page scan images are saved as reference assets, not placed behind recovered text. Never describe the source as an exact recovery of the original macros. `get_state.importing_pdf` indicates reconstruction activity. Avoid retrying an import after a timeout until checking the destination and current state.

The tool saves the current buffer safely before starting. It rejects a build, package installation, second import or open dialog. If the user edits or switches projects during reconstruction, `opened` is false and their work stays open; the newly created project path is still returned. Refresh the session ID from returned `state` if `opened` is true. Native equivalent: File → Import PDF as LaTeX Project.
