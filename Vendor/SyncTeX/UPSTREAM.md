SyncTeX by Jérôme Laurens.
Source: https://github.com/jlaurens/synctex
Pinned commit: 04cf8e3e8665ff203248d7af78ee1129afbc1b64
Upstream sources plus the patch below; standalone CLI linked with system zlib.

Local patch: `synctex_parser.c` carries TeX Live's fix for CVE-2026-63729, a heap use-after-free triggered by a malformed `.synctex` file. The fix is TeX Live commit `002dcd3eac30db5c352f53d4181737961cc7ee9a` (texlive-source, svn r78080), applied by hand to `_synctex_free_leaf`, `_synctex_free_input` and `_synctex_post_process_ref`, because upstream `jlaurens/synctex` didn't have it as of 2026-12-02. This version's `_synctex_free_node` is iterative and already detaches siblings, so it needed no change. Drop this patch when updating to an upstream that includes it.
