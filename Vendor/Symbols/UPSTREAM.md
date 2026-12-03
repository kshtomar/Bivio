# Symbol library and handwriting examples

Catalog and preview sprite: https://github.com/kirel/detexify at `196daf147ad114339231b839b393a79dd9e22a53` (Daniel Kirsch, MIT; license retained).
Recognizer reference and normalized handwriting snapshot: https://github.com/kirel/detexify-hs-backend at `555a97ff2484867ff4bb07c4269efc5f7d24800d` (code MIT).
Handwriting database license: https://github.com/kirel/detexify-data at `daf0cab646a7b5c3d16508a1982e3c397d13580a`. The handwriting database and derived `templates.bin` are distributed under the Open Database License 1.0 (ODbL), attributed to Detexify contributors. The source repository includes the original compressed snapshot, license and conversion script so the derived database can be regenerated. The installed app includes the derived database, attribution and licenses. No handwriting is uploaded by Workbench.

The native recognizer adapts the upstream per-stroke normalization and greedy dynamic-time-warping matching. `templates.bin` is a derivative database: a little-endian header LWSYM001, sample count (u32), then symbol index and point count (u16 each) followed by x/y pairs (u16, normalized to 0–65535). For classes with at least three examples, one original example is withheld as a test fixture. Source data are unchanged in `source-snapshot.json.gz`; the stored template coordinates are quantized to 16 bits.

Generated catalog: 1098 symbols, 1072 previews. Training: 42941 examples across 1072 classes; held-out fixtures: 1061. Upstream snapshots are preprocessed strokes, so held-out ranking tests evaluate that representation rather than a measured end-to-end handwriting accuracy.
