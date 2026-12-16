# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

Lu_Brain is a "human-like memory database": data pushed into receivers (recs) is saved as a
hierarchical net of neuron cells, and the net is then matched, restored or deleted. It is an Odin
port of the C project at `G:\odin\old\lu_brain`. With default configs it produces exactly the same
net, results and stats as the C code (`tests/brain_test.odin` `c_parity__test` locks in numbers
taken from the C version). Opt-in config fields add non-C behavior for accuracy, see
"Tuning" below. The code style follows `G:\odin\ode\ode_ecs`.

## Build, test, run

```sh
cd tests && odin test . -debug -o:none -define:ODIN_TEST_THREADS=1        # main suite (package lu_brain__tests)
cd tests && odin test . -o:speed -define:LU_VALIDATIONS=false             # same suite, asserts compiled out
cd src/lu_core && odin test .                                             # Pool, Mem_Track
cd src && odin check . -no-entry-point -vet                                # type check the library
cd samples/semeion && odin run . -o:speed -out:out/semeion.exe            # tuned; -define:SMN_BASELINE=true for C, -define:SMN_SEED=n
cd samples/semeion_eval && odin build . -o:speed -out:out/eval.exe && out/eval.exe -help   # 10-fold CV harness
cd samples/explain && odin run . -o:speed -out:out/explain.exe            # explainability / editing demo
```

`.vscode/tasks.json` has the same commands. Binaries go to the gitignored `out/` folders.
Compile-time switches are `LU_VALIDATIONS` (default true) and `LU_DEEP_DEBUG` (default false; traces save/match).

## Architecture

- **One flat package** `lu_brain` in `src/`, plus `src/lu_core` (generic `Pool($T)`, `Mem_Track`).
  `src/lu_brain.odin` is the public surface: defines, the `Error` union, and short aliases and proc
  groups (`push`, `save`, `match`, ...) over `typename__action` procedures.
- **Brain** (`brain.odin`) owns the config, the recs (fixed slice), `S` (the net), the `W_Manager`
  (wave registry) and the `La_Column` (labels). The sequence is init → `add_rec` → `build` → waves.
  Rebuilding or terminating fails while waves are registered.
- **S / space** (`s.odin`, `s_layer.odin`, `s_table.odin`): areas hold layers; `S_Layer` is a union
  of `^S_Layer_Comp` (VP cells per value step), `^S_Layer_Rec` (rec base, collects data) and
  `^S_Layer_N`. Layers link with `p` (parent, above) and `c` (children). The build order is fixed:
  area 2 is SEQ, 3 is FRAME, then one REC area per rec. `N_Addr` 0 is null because areas 0 and 1
  are reserved. Rec layers shrink by 1 in each dimension until `calc__is_last_layer`.
- **N cells** (`n.odin`): `N_Cell` lives in `S_Column.cells` (a growing `[dynamic]`, so cell
  pointers are unstable). Anything kept across allocations stores `{^S_Column, cell_ix}` or an
  `N_Addr`, never a `^N_Cell`. Links (child/parent/label lists) are singly linked lists in index
  pools (`N_Link_Mem`, `La_Link_Mem`), and index 0 is null.
- **Waves** (`wave.odin`): `Save_Wave` and `Match_Wave` are `Data_Wave`s (they push into a
  `Data_Seq`). Data is learned from the *difference* between two consecutive blocks, which is why
  callers push a blank frame first. `W_Rec` holds the Collect → Collect_And_Finish state machine.
  `Delete_Wave` and `Restore_Wave` work from labels or `N_Addr`s. Processors
  (`w_processors.odin`) are double-buffered `W_Queue`s.
- **Per-cell wave state** is fixed-size (`N_CELL__W_*_CELLS_SIZE`, one wave of each type).
  `config__validate` enforces this. Match cells are allocated lazily in the match wave's pool and
  carry an owner `N_Addr` so stale indexes are detected.

## Conventions to follow

- Keep the ode_ecs style: file header, indented import groups and sections, `///////` banners,
  `typename__action` names, `xxx__init(self, ..., allocator) -> Error` / `xxx__terminate`.
- Guard checks with `when VALIDATIONS do assert(...)`. Return `API_Error` values, written
  explicitly as `API_Error.X` because the implicit selector is ambiguous in the union.
- Do not change algorithm constants or order of operations (breakpoints 0.76 / 0.8, reverse child
  iteration, tie handling in `w_match_processor__add_result`) without re-checking
  `c_parity__test`. It mirrors the C skip-list result ordering on purpose.
- Only rec 0 is processed by waves, matching the C version (TODO in `data_wave__prepare_data`).
- The V (value) view and `example_02` from the C project are not ported (TODO).
- Every non-C option must default to C behavior (a new `Config` / `Rec_Comp_Config` field whose
  default reproduces C), so `c_parity__test` keeps passing. Set it explicitly in every `CONFIGS`
  entry.
- Tests use the `Fixture` in `tests/shared.odin`, which tracks memory and fails on leaks. Tests
  never replace `context.logger`.

## Tuning (non-C options)

Accuracy work is measured with `samples/semeion_eval` (stratified 10-fold CV on all 1,593 digits,
folds in parallel, every option a flag). Baseline (C) ~74.5%, tuned ~96.2%. The options:

- `Config.s_vp_parent_breakpoint` / `s_parent_breakpoint`: save reuse thresholds (C 0.76 / 0.8, read from `S_Table.config`).
- `Config.w_match_label_scoring`: `.Max` (C, keeps the skip-list tie hiding) / `.Sum` / `.Mean` (`w_la_match_cell__score`).
- `Config.s_save_max_level`: save builds rec layers only up to this level (frame/seq skipped); identical results at level-1 linking, ~130x fewer cells.
- `Config.w_match_max_level`: stop firing parents at this rec level (`S_Layer_Base.level`: rec base 0, comps -1, frame/seq top).
- `Rec_Comp_Config.p_fuzzy_radius` / `p_null_damping`: match-time VP firing in `s_view_p__fire_match`.
- `match_wave__set_sig_breakpoint`, `save_wave__link_level_to_label` (label every cell of a rec level).
- `CONFIGS[.Semeion_Tuned]` + `REC_CONFIGS[.Semeion_Tuned]`: one label per training sample at level 1,
  Sum scoring, blur 1, 3 value steps, fuzzy 1, match at ±1 px offsets, vote over the top 5,
  plus the 20 ideal digits of `samples/ideal_digits` saved as extra labeled samples (see `samples/semeion`).

Harness also has `-mode:Knn` / `-mode:Patch` baselines and `-holdout:Tune|Test` (fixed A/B halves,
seed 1000). Findings: `-mode:Patch` (patch score without the graph) gives identical predictions to the
tuned brain; kNN with the same blur + shift is as accurate (holdout B: kNN 95.7%, brain 95.3%) and
~12x faster. Keep the README "Honest comparison" section in sync when results change.

What did not help (10-fold CV): Sum/Mean scoring with class labels on the top cell, null damping
(background agreement drives propagation), training-time shift augmentation (same accuracy, 9x cost),
linking at level 2+ or several levels, 4+ value steps, k-voting beyond 5.

## Inspection and editing

- `src/inspect.odin`: `brain__level_layer`, `brain__get_n_cell`, `brain__is_cell_live`,
  `brain__cell_labels(_count)`, `brain__label_cells` (live cells only), `match_wave__fired_cells`
  (cells of a rec level that fired in the last match, with fire sig). Aliased in `lu_brain.odin`.
- `Config.w_delete_keep_labeled` (C: false): `delete_label` keeps cells still linked to other labels.
  Needed with per-sample labels + `s_save_max_level`, because level-1 cells then have no parents and
  C delete semantics would destroy patterns shared with other samples. `delete_neuron` always
  deletes (`W_Del_Item.force`) and unlinks the cell from its labels.
- Deleted cells keep their slot (`n_cell__is_blank`); cell memory is not reused (C TODO).
- `samples/explain` demonstrates sharing stats, evidence maps, forgetting with provenance and
  pattern pruning; keep its README excerpt in sync.

## Weights and learning

- Pattern weights (`w_match_processor__pattern_weight`, applied in `fire_n_labels_with_sig`):
  `Config.w_match_idf_power` (log((labels_used + 1) / n_cell.labels_count)^p, tuned 0.2) and
  `Config.w_match_purity_power` (majority `La_Cell.group` share ^p; set groups with
  `brain__set_label_group`). Both default 0 = C. `N_Cell.labels_count` caches the label list length;
  keep it in sync wherever `n_cell.labels` changes.
- Link weights: `La_Link.weight` (default 1 = C), `brain__link_weight` / `brain__adjust_link_weight`
  (clamped to [0, LA_LINK__WEIGHT_MAX]), `match_wave__reinforce` (src/learn.odin) adjusts only links
  of fired cells where promote and demote labels differ. Uses context.temp_allocator.
- Harness `-mode:Hybrid` (samples/semeion_eval/hybrid.odin): brain, kNN, re-rank, fusion and error
  overlap in one pass; `-idf`, `-purity`, `-learn-epochs`, `-learn-rate`, `-learn-mode`.
- Findings: idf 0.2 is the only lever with a holdout gain (95.3 -> 96.0); purity hurts; learning
  lowers leave-one-out training error but does not generalize; fusion ~ +0.3..0.6 CV, ~0 holdout.
- Harness `-evidence` (samples/semeion_eval/evidence.odin): evidence-map re-ranking of the top 30
  (sample, offset) candidates; per-candidate maps are rebuilt from `fired_cells` + `label_cells` and
  self-checked to sum to the brain score (`evidence check fails` must be 0). Variants A (mismatch
  regions), B (learned position weights, `-evidence-epochs`, `-evidence-rate`), C (two-class region).
  None beat the idf brain on the holdout; keep as a negative result.
- Harness `-idm` (samples/semeion_eval/idm.odin): image distortion model from matches at all 25
  offsets within ±2; "local" (per-patch ±1, no global shift) and "glob+loc" (global ±1 + per-patch ±1
  with penalties `-idm-mu-a/b/c`, voting like the brain; mu = 1 reproduces the brain exactly).
  `-link-level:N` makes the hybrid brain link/build/match at level N. No gain over the level-1 brain.
- Harness features (samples/semeion_eval/features.odin): `-deskew` (moments shear, applied before blur,
  also used in samples/semeion tuned mode) and `-dirs:N` / `-dir-only` / `-dir-steps` / `-dir-damping` /
  `-dir-fuzzy` (Sobel orientation channels as extra rec components). Hybrid mode pushes `Digit.features`
  with `FEATURE_DEPTH` channels; brain and kNN use the same features. Deskew: brain +0.4 CV (3 steps,
  shipped; +0.6 with 4 steps) / +0.3 holdout, kNN +1.2 / +1.6 (kNN now ahead). Directions: no gain.
- Contours (spatial change). Note the "change" the net learns is temporal (`w_cell_p__calc_p` =
  |this block - previous block|); with a blank first frame a still image is saved as its intensity.
  `Config.w_match_contour_boost` (0 = C) weights a cell's label signal by 1 + boost * contrast, the
  largest value-step range of the VP cells under it (looks 2 layers down: level 1 -> rec base -> VP;
  0 for higher cells). Harness `-contour-boost`, plus `-contour` (signed ON/OFF center-surround
  channels, `-contour-only`, `-contour-steps`, `-contour-damping`, `-contour-fuzzy`). All hurt: boost
  0.1 = -0.1 holdout / -0.1 CV and falls steadily with larger boosts (1: -2.4 on A); ON/OFF channels
  best with damping 0.5: brain -0.4 holdout / -0.9 CV, kNN -1.8 / -1.1; contour-only ~69% (brain).
  Same lesson as null damping: on binary digits the agreement of background and stroke interior
  carries as much evidence as the edges.
- Ideal digits: 20 hand-drawn 16x16 "perfect" digits (ASCII table, 1–3 styles per class) in the shared
  package `samples/ideal_digits`, used by samples/semeion (tuned) and samples/semeion_eval/prototype.odin. `-proto-show` prints them with contours. `-proto`: separate contour path,
  symmetric chamfer distance of the input's unblurred contour (`Digit.raw`) to every ideal, min over
  shifts `-proto-shift` (3 best), fused with the brain's top-5 class scores (variants fuse a / gate,
  fixed / broken counts). Ideals alone 72–75%; fusion -0.3..-0.8 on A but +0.4..+0.9 on holdout B,
  +0.1 CV: inconsistent, not a gain. `-proto-train`: the ideals are also saved into the brain as
  labeled samples (ids len(digits)+k, `sample__class`; candidates skip them; not with -evidence/-idm):
  +0.4 A, +0.6 holdout (96.85), +0.07/+0.12/+0.13 CV over seeds 1–3. Small, consistent gain.
- `Rec_Config.comp_configs` / `comp_configs_count` (0 = C, all components share `comp_config`):
  per-component value steps, fuzzy radius and null damping, via `rec_config__get_comp_config`.
- Position pooling (`Config.w_match_pool_radius` / `w_match_pool_min_level` / `w_match_pool_decay`, 0 = C):
  every N cell gets a position-free `N_Cell.shape_key` on save (hash of VP (comp, z) or of (child_pos,
  child key)); `S_Column.twins` maps key -> first cell (kept only when pooling). On match a fired cell at
  level >= min_level also fires the parents of its twins within +-radius columns (sig * decay^d), and
  parents keep the best sig per child slot (`W_Match_Cell.slot_sig`), so nothing is double counted.
  Harness `-pool`, `-pool-level` (default 1), `-pool-decay` (default 0.9) and `-few-shot:N` (N training
  digits per class, picked by a seeded `Eval.order`; hybrid mode only, `Hybrid_Brain.train` mask).
  Findings: full data, labels at level 3 + pool 1: 95.50 vs 95.75 (level 1, half A); level 4 + pool 95.88
  but ~2 s/digit. Pooling from level 0 or radius 2 collapses (background twins). 10-shot: +1.6 half A CV
  (5 seeds), +1.5 holdout (88.5 -> 90.0, 5/5 seeds; kNN 88.9). 30-shot: +0.65 half A but -0.7 holdout:
  no gain. Pooling helps only with scarce data.
- Drawing order (samples/semeion_eval/strokes.odin, `-strokes:K`, `-stroke-prefix`, `-stroke-damping`,
  `-strokes-show`): Zhang-Suen skeleton of `Digit.raw`, walked from the top-left end point (straightest
  neighbour first), cut into K equal path segments, ink assigned by BFS to the nearest skeleton pixel;
  `Digit.stroke_frames` are cumulative blurred frames. A separate `Stroke_Brain` (labels sample * K + k at
  level 1) saves/matches with save_step/match_step: deltas (blank, f1, f2, ...: each step = new segment)
  or `-stroke-prefix` (blank before every frame: each step = drawing so far). Variants aligned / slack
  (k +-1) / unordered / fused with the still brain. K = 1 reproduces the still brain (94.75 vs 95.75,
  per-sample best offset instead of top (sample, offset)). Results half A: deltas K4 79.3 aligned (slack
  61, unordered 56; damping makes it worse), prefix K2 90.75 / K4 86.9; fusion 94.0..95.25 < 95.75.
  10-shot (3 seeds): 75–80 alone vs 86–90 still, fusion -1.5..+1.0. Negative: the reconstructed order is
  not consistent across writers, and per-step scores are weaker than one whole-image score.
- Top-down restore and deform (samples/semeion_eval/deform.odin, `-deform`, needs `-proto-train`; `-deform-grid`
  3, `-deform-lambda-d` 0.05, `-deform-lambda-s` (tuned 0.1 on half A, default 0.5), `-deform-cands` 10,
  `-deform-alpha`): `Hybrid_Brain.restore_wave` restores label images (exact: equals the quantized stored
  image); input quantized to the value steps; smooth warp = bilinear displacement field on a G x G
  control grid, energy SSD + lambda_d |d|^2 + lambda_s neighbour differences, coordinate descent from the
  best rigid shift. Results (lambda_s 0.1): rerank of the brain's top 10: holdout 96.85 -> 97.86 (kNN
  97.35), CV seeds 1-3 97.24 -> 97.86 (kNN 97.62); rigid rerank worse than the brain; kNN's top 10 bent
  the same way: holdout 97.86, CV 97.95, so the gain is elastic matching, not the brain. Ideals alone 64
  rigid -> 70-76 bent; brain + ideal fit fusion never better (fixes 0-1, breaks 4-7).
