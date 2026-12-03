---
name: latex-workbench
description: Control the local LaTeX Workbench macOS app through its MCP tools. Use for live editor changes, project files, compilation and PDF export, or source/PDF navigation in Workbench.
---

Use the `latex-workbench` MCP tools for app operations. They act on the running editor, including unsaved human edits. For visual layout review, use live screenshots as well.

## Work on the current project

- Start with `get_state`. Use its `session_id` for project tools; refresh after a project switch. Open another project only when that is part of the user's request.
- Use `list_files` and `read_file` rather than assuming disk matches the editor. `read_file` returns the live buffer if the file is open.
- Pass the returned `sha256` as `expected_sha256` to `apply_edit`. Edit offsets and lengths count **UTF-16 code units** in the original text, like JavaScript string indexes. Python character indexes can differ. Apply non-overlapping edits in one call.
- Normal autosave still runs after an agent edit, even with Auto compilation off. `save_file` explicitly saves the current buffer. A disk conflict returns an error without a dialog; reconcile the human and disk edits rather than forcing a save.
- `CONTENT_CONFLICT` or `SESSION_CHANGED` means read again before deciding on the next edit. After a timeout, inspect state before retrying a write; an accepted operation may still be running.

## Compile and inspect

- `compile` waits and returns `success`, timing and structured file/line diagnostics. A failed build can return `success: false` without an MCP tool error. Use `get_build_log` for details, then correct source within the user's scope.
- `export_pdf` builds pending edits when needed and returns the actual saved path beside the main `.tex`. Do not infer its destination from a previous build path.
- `get_pdf_text` reads the displayed PDF; check `get_state.pdf_current` because a failed build preserves the last successful PDF.
- `jump_to_pdf` uses one-based source line/column and returns a page and coordinates. `jump_to_source` accepts one-based page and PDF points from the media box's bottom-left. Mappings can resolve generated text or math to a containing source line.
- `rename_file`, `duplicate_file`, `get_file_info` and `set_main_document` use app operations. A rename does not rewrite `\input`, `\include` or image references; update relevant references when the user asks for a complete rename. Renaming an exported PDF does not rename its source.
- Project file tools reject traversal, symlinks escaping the project, and internal `.folio` paths. The plugin does not grant blanket permission for unrelated files or actions.

## If the MCP tools are not loaded in this chat

Use [scripts/workbench.sh](scripts/workbench.sh), a deterministic MCP client for the installed app. Run it with `get_state` first. For other tools, supply the JSON arguments on stdin, preferably from a temporary file to preserve source text and quoting:

```sh
/path/to/this/skill/scripts/workbench.sh read_file < /private/tmp/workbench-request.json
```

`--list` discovers the installed MCP tool schemas. The updated app is at `~/Applications/LaTeX Workbench.app`; the client starts it when necessary. This requires Node.js on the same Mac. If the app/bridge is unavailable, report that specific failure instead of silently switching to a different compiler or assuming a build succeeded.
