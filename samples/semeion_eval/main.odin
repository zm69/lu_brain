/*
    2026 (c) Zaya, https://github.com/zm69

    Semeion evaluation harness: stratified k-fold cross-validation on all 1,593 digits.

    Every option is a command-line flag, so parameters can be tuned without recompiling.
    Defaults reproduce the C algorithm (the baseline).

    Run from this folder:
        odin build . -o:speed -out:out/eval.exe
        out/eval.exe                                   # baseline, 10 folds
        out/eval.exe -scoring:Sum -link-layers:3       # try options
        out/eval.exe -help
*/
package semeion_eval

// Base
    import "base:runtime"

// Core
    import "core:flags"
    import "core:fmt"
    import "core:math/rand"
    import "core:mem"
    import "core:os"
    import "core:slice"
    import "core:strconv"
    import "core:strings"
    import "core:sync"
    import "core:thread"
    import "core:time"

// Lu
    import lu "../../src"

///////////////////////////////////////////////////////////////////////////////
// Options

    Options :: struct {
        data: string                `usage:"Path to semeion.data."`,
        folds: int                  `usage:"Number of cross-validation folds."`,
        seed: u64                   `usage:"Seed for the fold split."`,
        threads: int                `usage:"Folds evaluated in parallel."`,

        // Brain
        bp: f64                     `usage:"Match sig breakpoint (C: 0.4 in the sample)."`,
        vp_bp: f64                  `usage:"Save breakpoint for parents of VP cells (C: 0.76)."`,
        n_bp: f64                   `usage:"Save breakpoint for parents of N cells (C: 0.8)."`,
        scoring: lu.Label_Scoring   `usage:"Label scoring: Max (C), Sum, Mean."`,
        results: int                `usage:"Match results kept per match."`,

        // Rec
        steps: int                  `usage:"Value steps per pixel (p_neu_size, C: 2)."`,
        fuzzy: int                  `usage:"Fuzzy radius in value steps (C: 0)."`,
        null_damping: f64           `usage:"Damping of background (z = 0) cells on match, 0..1 (C: 0)."`,

        // Sample
        blur: int                   `usage:"Box blur radius applied to every image (0 = none)."`,
        shift: int                  `usage:"Also train shifted copies within +-shift pixels."`,
        match_shift: int            `usage:"Match at every offset within +-match-shift pixels, keep the best scores."`,
        dedup: bool                 `usage:"Count each training sample once in the top results (best offset)."`,
        link_layers: int            `usage:"Also link labels to every cell of the top N rec layers."`,
        link_frame: bool            `usage:"Also link labels to the frame layers."`,
        link_skip: int              `usage:"Skip the top M rec layers before linking link-layers."`,
        link_level: int             `usage:"Link labels to every cell of the rec layer at this level (1 = just above the rec base)."`,
        stop: bool                  `usage:"Stop match propagation at link-level (faster, same results for labels at that level)."`,
        no_seq_link: bool           `usage:"Do not link labels to the top seq cell."`,
        per_sample: bool            `usage:"Label = training sample id; the class is voted over the top results."`,
        retry: bool                 `usage:"Retry with lower breakpoints when a match returns nothing."`,

        mode: Mode                  `usage:"Brain (Lu_Brain), Knn (pixel k-nearest-neighbour) or Patch (patch score without the graph)."`,
        holdout: Holdout            `usage:"None: CV on all digits. Tune: CV on half A only. Test: train on A, test once on half B."`,
        stop_save: bool             `usage:"Build the net only up to link-level on save (s_save_max_level)."`,
        candidates: int             `usage:"Hybrid: distinct brain candidates passed to kNN re-ranking / fusion."`,
        idf: f64                    `usage:"Hybrid: pattern weight idf power (Config.w_match_idf_power, 0 = off)."`,
        purity: f64                 `usage:"Hybrid: pattern weight class-purity power (Config.w_match_purity_power, 0 = off)."`,
        learn_epochs: int           `usage:"Hybrid: leave-one-out correction passes over the training digits (reinforce)."`,
        learn_rate: f64             `usage:"Hybrid: reinforce rate."`,
        learn_mode: Learn_Mode      `usage:"Hybrid: Both (demote the wrong winner, promote the right one), Demote or Promote only."`,
        evidence: bool              `usage:"Hybrid: evidence-map re-ranking variants A, B, C (evidence.odin)."`,
        idm: bool                   `usage:"Hybrid: image distortion model variants (idm.odin)."`,
        deskew: bool                `usage:"Shear every digit upright (moments) before blurring."`,
        dirs: int                   `usage:"Hybrid: stroke orientation channels (rec depth +dirs), 0 = off."`,
        dir_only: bool              `usage:"Hybrid: use only the orientation channels, no intensity."`,
        dir_steps: int              `usage:"Hybrid: value steps of the orientation channels (0 = same as steps)."`,
        dir_damping: f64            `usage:"Hybrid: null damping of the orientation channels (zero = no edge)."`,
        dir_fuzzy: int              `usage:"Hybrid: fuzzy radius of the orientation channels."`,
        contour: bool               `usage:"Hybrid: signed ON/OFF center-surround contour channels (rec depth +2)."`,
        contour_only: bool          `usage:"Hybrid: no intensity channel (with -contour and/or -dirs)."`,
        contour_steps: int          `usage:"Hybrid: value steps of the contour channels (0 = same as steps)."`,
        contour_damping: f64        `usage:"Hybrid: null damping of the contour channels (zero = no change)."`,
        contour_fuzzy: int          `usage:"Hybrid: fuzzy radius of the contour channels."`,
        contour_boost: f64          `usage:"Hybrid: weight level-1 patterns by 1 + boost * contrast (Config.w_match_contour_boost, 0 = off)."`,
        proto: bool                 `usage:"Hybrid: contour path to hand-drawn ideal digits (prototype.odin), fused with the brain."`,
        proto_shift: int            `usage:"Hybrid: shift tolerance of the contour path in pixels."`,
        proto_threshold: f64        `usage:"Hybrid: ink threshold for contours."`,
        proto_show: bool            `usage:"Print the ideal digits and their contours, then exit."`,
        proto_train: bool           `usage:"Hybrid: also save the ideal digits into the brain as labeled samples."`,
        idm_mu_a: f64               `usage:"Hybrid: IDM displacement penalty a."`,
        idm_mu_b: f64               `usage:"Hybrid: IDM displacement penalty b."`,
        idm_mu_c: f64               `usage:"Hybrid: IDM displacement penalty c."`,
        evidence_epochs: int        `usage:"Hybrid: perceptron passes for the B position weights (0 = skip B)."`,
        evidence_rate: f64          `usage:"Hybrid: learning rate of the B position weights."`,
        pool: int                   `usage:"Hybrid: position pooling radius (Config.w_match_pool_radius, 0 = off)."`,
        pool_level: int             `usage:"Hybrid: pool cells from this rec level up (Config.w_match_pool_min_level)."`,
        pool_decay: f64             `usage:"Hybrid: pooled sig * decay^distance (Config.w_match_pool_decay)."`,
        strokes: int                `usage:"Hybrid: learn every digit as K drawing segments in order (strokes.odin), 0 = off."`,
        stroke_damping: f64         `usage:"Hybrid: null damping (no-change cells) of the stroke brain, 0..1."`,
        stroke_prefix: bool         `usage:"Hybrid: learn the growing drawing (segments 1..k, a blank before each) instead of each new segment."`,
        strokes_show: bool          `usage:"Print the traced drawing order of a few digits per class, then exit (needs -strokes)."`,
        deform: bool                `usage:"Hybrid: restore stored digits from the brain and bend them to fit the input (deform.odin), needs -proto-train."`,
        deform_grid: int            `usage:"Hybrid: control points per side of the displacement field (1 = global shift only)."`,
        deform_lambda_d: f64        `usage:"Hybrid: cost of a displacement, per px^2 at a control point."`,
        deform_lambda_s: f64        `usage:"Hybrid: cost of uneven displacements between neighbouring control points."`,
        deform_cands: int           `usage:"Hybrid: distinct brain candidates restored and fitted for re-ranking."`,
        deform_alpha: f64           `usage:"Hybrid: weight of the ideal fit in the fusion with the brain's class scores."`,
        few_shot: int               `usage:"Hybrid: train on only this many digits per class of the training folds (0 = all)."`,

        verbose: bool               `usage:"Print per-fold results."`,
    }

    Mode :: enum {
        Brain,
        Knn,
        Patch,
        Hybrid,
    }

    Learn_Mode :: enum {
        Both,
        Demote,
        Promote,
    }

    Holdout :: enum {
        None,
        Tune,
        Test,
    }

    // Seed of the A/B holdout split; fixed so that B stays untouched while tuning.
    HOLDOUT_SEED :: 1000

    options__default :: proc() -> Options {
        return Options{
            data = "../semeion/data/semeion.data",
            folds = 10,
            seed = 1,
            threads = 8,
            bp = 0.4,
            vp_bp = 0.76,
            n_bp = 0.8,
            scoring = .Max,
            results = 3,
            steps = 2,
            fuzzy = 0,
            null_damping = 0,
            candidates = 20,
            learn_rate = 0.1,
            evidence_epochs = 3,
            idm_mu_a = 0,
            idm_mu_b = 0.05,
            idm_mu_c = 0.1,
            evidence_rate = 0.02,
            proto_shift = 2,
            proto_threshold = 0.5,
            pool_level = 1,
            deform_grid = 3,
            deform_lambda_d = 0.05,
            deform_lambda_s = 0.5,
            deform_cands = 10,
            deform_alpha = 0.5,
            pool_decay = 0.9,
        }
    }

///////////////////////////////////////////////////////////////////////////////
// Data

    DIGIT__W :: 16
    DIGIT__H :: 16
    DIGIT__PIXEL_COUNT :: DIGIT__W * DIGIT__H
    DIGIT__VALUE_COUNT :: 10

    Pixels :: [DIGIT__PIXEL_COUNT]lu.Value

    Digit :: struct {
        name: int,
        pixels: Pixels,
        raw: Pixels,            // deskewed (if asked) but not blurred, for contours
        features: []lu.Value,   // hybrid mode input, see features.odin
        stroke_frames: [][]lu.Value, // -strokes: cumulative drawing frames, see strokes.odin
    }

    BLANK_PIXELS: Pixels

    data__load :: proc(file_name: string) -> (digits: [dynamic]Digit, ok: bool) {
        bytes, err := os.read_entire_file(file_name, context.allocator)
        if err != nil {
            fmt.eprintfln("Could not open file %v: %v", file_name, err)
            return
        }
        defer delete(bytes)

        text := string(bytes)
        for line in strings.split_lines_iterator(&text) {
            fields := strings.fields(line, context.temp_allocator)
            if len(fields) < DIGIT__PIXEL_COUNT + DIGIT__VALUE_COUNT do continue

            digit := Digit{ name = -1 }
            for i in 0..<DIGIT__PIXEL_COUNT do digit.pixels[i], _ = strconv.parse_f64(fields[i])
            for i in 0..<DIGIT__VALUE_COUNT {
                if v, _ := strconv.parse_int(fields[DIGIT__PIXEL_COUNT + i]); v != 0 do digit.name = i
            }
            if digit.name >= 0 do append(&digits, digit)
        }
        free_all(context.temp_allocator)

        return digits, true
    }

    // Box blur with the given radius; averages only in-bounds pixels.
    pixels__blur :: proc(src: ^Pixels, radius: int) -> (dst: Pixels) {
        for y in 0..<DIGIT__H {
            for x in 0..<DIGIT__W {
                sum: lu.Value
                count := 0
                for dy in -radius..=radius {
                    for dx in -radius..=radius {
                        sx, sy := x + dx, y + dy
                        if sx < 0 || sy < 0 || sx >= DIGIT__W || sy >= DIGIT__H do continue
                        sum += src[sy * DIGIT__W + sx]
                        count += 1
                    }
                }
                dst[y * DIGIT__W + x] = sum / lu.Value(count)
            }
        }
        return
    }

    // Stratified split: every digit class is shuffled and dealt round-robin to the folds.
    folds__make :: proc(digits: []Digit, folds: int, seed: u64) -> []int {
        fold_of := make([]int, len(digits))

        gen_state := rand.create(seed)
        gen := runtime.default_random_generator(&gen_state)

        for name in 0..<DIGIT__VALUE_COUNT {
            ixs: [dynamic]int
            defer delete(ixs)
            for d, i in digits do if d.name == name do append(&ixs, i)

            rand.shuffle(ixs[:], gen)
            for ix, k in ixs do fold_of[ix] = k % folds
        }

        return fold_of
    }

///////////////////////////////////////////////////////////////////////////////
// Fold

    Fold_Result :: struct {
        tested: int,
        correct: int,
        top3: int,
        no_result: int,
        train_sec: f64,
        match_sec: f64,
        cells: int,
        peak_mb: f64,
        variants: [Variant]int,
        learn_errors_first: int,    // training errors in the first / last correction pass
        learn_errors_last: int,
        err: lu.Error,
    }

    Eval :: struct {
        opts: Options,
        digits: []Digit,        // already blurred if requested
        fold_of: []int,
        next_fold: int,         // atomic work counter
        results: []Fold_Result,
        order: []int,           // seeded permutation of the digits, picks the -few-shot samples
    }

    // Training digits of a fold: every digit outside it, or with -few-shot the first few_shot per
    // class in eval.order.
    eval__train_mask :: proc(eval: ^Eval, fold: int) -> []bool {
        mask := make([]bool, len(eval.digits))
        taken: [DIGIT__VALUE_COUNT]int

        for i in eval.order {
            if eval.fold_of[i] == fold || eval.fold_of[i] < 0 do continue

            name := eval.digits[i].name
            if eval.opts.few_shot > 0 && taken[name] >= eval.opts.few_shot do continue

            taken[name] += 1
            mask[i] = true
        }
        return mask
    }

    fold__run :: proc(eval: ^Eval, fold: int) -> (r: Fold_Result) {
        switch eval.opts.mode {
            case .Brain: r.err = fold__run_internal(eval, fold, &r)
            case .Knn: fold__run_knn(eval, fold, &r)
            case .Patch: fold__run_patch(eval, fold, &r)
            case .Hybrid: r.err = fold__run_hybrid(eval, fold, &r)
        }
        return
    }

    fold__run_internal :: proc(eval: ^Eval, fold: int, r: ^Fold_Result) -> lu.Error {
        opts := &eval.opts

        config := lu.CONFIGS[.Semeion_01]
        // capacities only, they grow on demand and do not change results
        config.s_column_h = 16
        config.n_link_mem_size = 16
        config.w_match_processor_queue_size = 4096
        config.w_match_cells_size_per_wave = 1 << 16
        config.la_link_mem_size = 1024
        copies := (2 * opts.shift + 1) * (2 * opts.shift + 1)
        if opts.per_sample do config.la_labels_size = len(eval.digits) * copies
        // algorithm
        config.w_match_sig_breakpoint = opts.bp
        config.s_vp_parent_breakpoint = opts.vp_bp
        config.s_parent_breakpoint = opts.n_bp
        config.w_match_label_scoring = opts.scoring
        config.w_match_results_size = opts.results
        if opts.stop do config.w_match_max_level = opts.link_level
        if opts.stop_save do config.s_save_max_level = opts.link_level

        rec_config := lu.REC_CONFIGS[.Mono1_Image]
        rec_config.comp_config.p_neu_size = opts.steps
        rec_config.comp_config.p_fuzzy_radius = opts.fuzzy
        rec_config.comp_config.p_null_damping = opts.null_damping

        // peak memory of the brain and its waves
        tracking: mem.Tracking_Allocator
        mem.tracking_allocator_init(&tracking, context.allocator)
        defer mem.tracking_allocator_destroy(&tracking)
        defer r.peak_mb = f64(tracking.peak_memory_allocated) / (1024 * 1024)

        brain: lu.Brain
        lu.brain_init(&brain, config, mem.tracking_allocator(&tracking)) or_return
        defer lu.brain_terminate(&brain)

        rec := lu.add_rec(&brain, DIGIT__W, DIGIT__H, 1, rec_config) or_return
        lu.build(&brain) or_return

        save_wave: lu.Save_Wave
        lu.save_wave_init(&save_wave, &brain) or_return
        defer lu.save_wave_terminate(&save_wave)

        match_wave: lu.Match_Wave
        lu.match_wave_init(&match_wave, &brain) or_return
        defer lu.match_wave_terminate(&match_wave)

        //
        // Train
        //
        seq_area_ix := lu.s__get_area_by_tag(&brain.s, .Seq).area_ix
        frame_area := lu.s__get_area_by_tag(&brain.s, .Frame)
        rec_area := lu.s__get_rec_area(&brain.s, 0)

        start := time.tick_now()

        for &d, i in eval.digits {
            if eval.fold_of[i] == fold || eval.fold_of[i] < 0 do continue

            copy_ix := 0
            for dy in -opts.shift..=opts.shift {
                for dx in -opts.shift..=opts.shift {
                    defer copy_ix += 1

                    lu.set_dest_start_pos(rec, dx, dy)

                    lu.push(&save_wave, rec, BLANK_PIXELS[:], DIGIT__W, DIGIT__H, 1) or_return
                    lu.push(&save_wave, rec, d.pixels[:], DIGIT__W, DIGIT__H, 1) or_return
                    lu.save(&save_wave) or_return

                    // per sample: every shifted copy is its own candidate (label / copies = sample)
                    label := opts.per_sample ? i * copies + copy_ix : d.name

                    if !opts.no_seq_link do lu.link_to_label(&save_wave, seq_area_ix, 0, 0, 0, label) or_return

                    if opts.link_frame {
                        for li in 0..<len(frame_area.layers) {
                            lu.link_to_label(&save_wave, frame_area.area_ix, li, 0, 0, label) or_return
                        }
                    }

                    if opts.link_level > 0 {
                        for layer, li in rec_area.layers {
                            n, ok := layer.(^lu.S_Layer_N)
                            if !ok || n.level != opts.link_level do continue
                            for y in 0..<n.s_table.h {
                                for x in 0..<n.s_table.w {
                                    lu.link_to_label(&save_wave, rec_area.area_ix, li, x, y, label) or_return
                                }
                            }
                        }
                    }

                    // top N plain N layers of the rec area
                    linked := 0
                    skipped := 0
                    #reverse for layer, li in rec_area.layers {
                        if linked >= opts.link_layers do break
                        n, ok := layer.(^lu.S_Layer_N)
                        if !ok do break
                        if skipped < opts.link_skip {
                            skipped += 1
                            continue
                        }
                        for y in 0..<n.s_table.h {
                            for x in 0..<n.s_table.w {
                                lu.link_to_label(&save_wave, rec_area.area_ix, li, x, y, label) or_return
                            }
                        }
                        linked += 1
                    }
                }
            }
        }

        lu.set_dest_start_pos(rec, 0, 0)

        r.train_sec = time.duration_seconds(time.tick_since(start))
        r.cells = lu.get_net_stats(&brain).cells_count

        //
        // Test
        //
        start = time.tick_now()

        for &d, i in eval.digits {
            if eval.fold_of[i] != fold do continue

            r.tested += 1

            // results of every offset, best first, at most opts.results
            combined := make([dynamic]lu.Label, 0, opts.results * 25, context.temp_allocator)

            for dy in -opts.match_shift..=opts.match_shift {
                for dx in -opts.match_shift..=opts.match_shift {
                    lu.set_dest_start_pos(rec, dx, dy)

                    results := match_digit(&match_wave, rec, &d) or_return

                    if len(results) == 0 && opts.retry {
                        for factor in ([]f64{ 0.75, 0.5, 0.25 }) {
                            lu.set_match_sig_breakpoint(&match_wave, opts.bp * factor) or_return
                            results = match_digit(&match_wave, rec, &d) or_return
                            if len(results) > 0 do break
                        }
                        lu.set_match_sig_breakpoint(&match_wave, opts.bp) or_return
                    }

                    append(&combined, ..results)
                }
            }
            lu.set_dest_start_pos(rec, 0, 0)

            slice.stable_sort_by(combined[:], proc(a, b: lu.Label) -> bool { return a.sig > b.sig })
            if opts.dedup do dedup_results(&combined)
            results := combined[:min(len(combined), opts.results)]

            if len(results) == 0 {
                r.no_result += 1
                free_all(context.temp_allocator)
                continue
            }

            rank := class_rank(eval, results, d.name)
            if rank == 0 do r.correct += 1
            if rank < 3 do r.top3 += 1

            free_all(context.temp_allocator)
        }

        r.match_sec = time.duration_seconds(time.tick_since(start))

        return nil
    }

    // Rank (0 = best) of the true class in a deterministic class ranking: classes by summed score,
    // ties broken by which class appears first in the results. rank == 0 means "predicted".
    // Without per_sample, result ids are classes already and the library ranking is used.
    class_rank :: proc(eval: ^Eval, results: []lu.Label, name: int) -> int {
        copies := (2 * eval.opts.shift + 1) * (2 * eval.opts.shift + 1)

        if !eval.opts.per_sample {
            for res, k in results do if res.id == name do return k
            return max(int)
        }

        scores: [DIGIT__VALUE_COUNT]lu.Value
        first_seen: [DIGIT__VALUE_COUNT]int
        for &f in first_seen do f = max(int)

        for res, k in results {
            class := eval.digits[res.id / copies].name
            scores[class] += res.sig
            if first_seen[class] == max(int) do first_seen[class] = k
        }

        if first_seen[name] == max(int) do return max(int)

        rank := 0
        for c in 0..<DIGIT__VALUE_COUNT {
            if c == name || first_seen[c] == max(int) do continue
            if scores[c] > scores[name] || (scores[c] == scores[name] && first_seen[c] < first_seen[name]) do rank += 1
        }
        return rank
    }

    // Keeps the best entry per label id (results are sorted best first).
    dedup_results :: proc(results: ^[dynamic]lu.Label) {
        n := 0
        outer: for r in results {
            for kept in results[:n] do if kept.id == r.id do continue outer
            results[n] = r
            n += 1
        }
        resize(results, n)
    }

    match_digit :: proc(match_wave: ^lu.Match_Wave, rec: ^lu.Rec, d: ^Digit) -> (results: []lu.Label, err: lu.Error) {
        lu.push(match_wave, rec, BLANK_PIXELS[:], DIGIT__W, DIGIT__H, 1) or_return
        lu.push(match_wave, rec, d.pixels[:], DIGIT__W, DIGIT__H, 1) or_return
        lu.match(match_wave) or_return
        return lu.match_results(match_wave), nil
    }

    worker :: proc(eval: ^Eval) {
        for {
            fold := sync.atomic_add(&eval.next_fold, 1)
            if fold >= eval.opts.folds do return

            eval.results[fold] = fold__run(eval, fold)

            if eval.opts.verbose {
                r := eval.results[fold]
                fmt.printfln(
                    "  fold %2d: %3d/%3d (%.1f%%), no result %d, cells %v, train %.1fs, match %.1fs, err %v",
                    fold, r.correct, r.tested, f64(r.correct) * 100 / f64(max(r.tested, 1)),
                    r.no_result, r.cells, r.train_sec, r.match_sec, r.err,
                )
            }
        }
    }

///////////////////////////////////////////////////////////////////////////////
// Main

    main :: proc() {
        opts := options__default()
        flags.parse_or_exit(&opts, os.args, .Odin)

        digits, ok := data__load(opts.data)
        if !ok do os.exit(1)
        defer delete(digits)

        if opts.deskew {
            for &d in digits do d.pixels = pixels__deskew(&d.pixels)
        }

        for &d in digits do d.raw = d.pixels

        PROTOTYPES = prototypes__load(opts.proto_threshold)
        defer prototypes__destroy(PROTOTYPES)

        if opts.proto_show {
            prototypes__show(digits[:], opts.proto_threshold)
            return
        }

        if opts.strokes < 0 || opts.strokes > STROKES__MAX || (opts.strokes > 0 && opts.mode != .Hybrid) {
            fmt.eprintfln("-strokes must be 0..%v and needs -mode:Hybrid", STROKES__MAX)
            os.exit(1)
        }

        if opts.strokes_show {
            strokes__show(digits[:], max(opts.strokes, 4), opts.proto_threshold)
            return
        }

        if opts.deform && (!opts.proto_train || opts.mode != .Hybrid || opts.deform_grid < 1 || opts.deform_grid > DEFORM__GRID_MAX) {
            fmt.eprintfln("-deform needs -mode:Hybrid -proto-train and -deform-grid 1..%v", DEFORM__GRID_MAX)
            os.exit(1)
        }

        if opts.few_shot > 0 && opts.mode != .Hybrid {
            fmt.eprintln("-few-shot needs -mode:Hybrid")
            os.exit(1)
        }

        if opts.proto_train && (opts.evidence || opts.idm) {
            fmt.eprintln("-proto-train cannot be combined with -evidence or -idm")
            os.exit(1)
        }

        if opts.blur > 0 {
            for &d in digits do d.pixels = pixels__blur(&d.pixels, opts.blur)
        }

        feature_options := Feature_Options{ dirs = opts.dirs, contour = opts.contour, no_intensity = opts.dir_only || opts.contour_only }
        FEATURE_KINDS = features__kinds(feature_options)
        defer delete(FEATURE_KINDS)
        FEATURE_DEPTH = len(FEATURE_KINDS)
        if FEATURE_DEPTH == 0 {
            fmt.eprintln("No input channels: -contour-only / -dir-only need -contour or -dirs")
            os.exit(1)
        }
        FEATURE_BLANK = make([]lu.Value, DIGIT__PIXEL_COUNT * FEATURE_DEPTH)
        defer delete(FEATURE_BLANK)
        for &d in digits do d.features = features__build(&d.pixels, feature_options)
        defer for d in digits do delete(d.features)

        if opts.strokes > 0 {
            if FEATURE_DEPTH != 1 {
                fmt.eprintln("-strokes works on the intensity channel only")
                os.exit(1)
            }
            for &d in digits {
                m := strokes__trace(&d.raw, opts.strokes, opts.proto_threshold)
                d.stroke_frames = strokes__frames(&d.raw, &m, opts.strokes, opts.blur)
            }
            free_all(context.temp_allocator)
        }
        defer for d in digits {
            for f in d.stroke_frames do delete(f)
            delete(d.stroke_frames)
        }
        for &p in PROTOTYPES {
            pixels := opts.blur > 0 ? pixels__blur(&p.pixels, opts.blur) : p.pixels
            p.features = features__build(&pixels, feature_options)
        }

        fold_of := folds__make(digits[:], opts.folds, opts.seed)
        defer delete(fold_of)

        if opts.holdout != .None {
            // stratified A / B halves, always the same split
            in_b := folds__make(digits[:], 2, HOLDOUT_SEED)
            defer delete(in_b)

            switch opts.holdout {
                case .None:
                case .Tune:
                    // CV inside A only; B is never trained on or tested
                    a_digits := make([dynamic]Digit)
                    defer delete(a_digits)
                    a_ixs := make([dynamic]int)
                    defer delete(a_ixs)
                    for d, i in digits do if in_b[i] == 0 { append(&a_digits, d); append(&a_ixs, i) }

                    a_folds := folds__make(a_digits[:], opts.folds, opts.seed)
                    defer delete(a_folds)

                    for &f in fold_of do f = -1
                    for ix, k in a_ixs do fold_of[ix] = a_folds[k]
                case .Test:
                    // one "fold": test on B (fold 0), train on A
                    opts.folds = 1
                    for &f, i in fold_of do f = in_b[i] == 1 ? 0 : 1
            }
        }

        order := make([]int, len(digits))
        defer delete(order)
        {
            for &o, i in order do o = i
            gen_state := rand.create(opts.seed + 7919)
            rand.shuffle(order, runtime.default_random_generator(&gen_state))
        }

        eval := Eval{
            opts = opts,
            digits = digits[:],
            fold_of = fold_of,
            results = make([]Fold_Result, opts.folds),
            order = order,
        }
        defer delete(eval.results)

        start := time.tick_now()

        threads := make([]^thread.Thread, max(1, min(opts.threads, opts.folds)))
        defer delete(threads)
        for &t in threads do t = thread.create_and_start_with_poly_data(&eval, worker)
        thread.join_multiple(..threads)
        for t in threads do thread.destroy(t)

        total: Fold_Result
        for r in eval.results {
            if r.err != nil {
                fmt.eprintfln("Fold failed: %v", r.err)
                os.exit(1)
            }
            total.tested += r.tested
            total.correct += r.correct
            total.top3 += r.top3
            total.no_result += r.no_result
            total.train_sec += r.train_sec
            total.match_sec += r.match_sec
            total.cells += r.cells
            total.peak_mb = max(total.peak_mb, r.peak_mb)
            for v in Variant do total.variants[v] += r.variants[v]
            total.learn_errors_first += r.learn_errors_first
            total.learn_errors_last += r.learn_errors_last
        }

        if opts.mode == .Hybrid {
            if opts.learn_epochs > 0 {
                fmt.printfln("  learning: leave-one-out training errors %d (first pass) -> %d (last pass), summed over folds",
                    total.learn_errors_first, total.learn_errors_last)
            }
            for v in Variant {
                if v >= .Ev_A1_0 && v <= .Ev_C_K5 && !opts.evidence do continue
                if v >= .Idm_Local_A && v <= .Idm_Global_C && !opts.idm do continue
                if (v >= .Proto_Only && v <= .Proto_Gate || v >= .Proto_Fixed && v <= .Proto_Broken) && !opts.proto do continue
                if v == .Ev_Check_Fails && !opts.evidence do continue
                if v >= .Stroke_Aligned && v <= .Stroke_Fuse && opts.strokes == 0 do continue
                if (v >= .Deform_Ideal_Rigid && v <= .Deform_Fuse || v >= .Deform_Fixed) && !opts.deform do continue
                if v < .Only_Brain_Wrong {
                    fmt.printfln("  %-16s %.2f%%", VARIANT__NAMES[v], f64(total.variants[v]) * 100 / f64(total.tested))
                } else {
                    fmt.printfln("  %-16s %d digits", VARIANT__NAMES[v], total.variants[v])
                }
            }
        }

        fmt.printfln(
            "%v: accuracy %.2f%% (%d/%d), top3 %.2f%%, no result %d, avg cells %v, peak %.0f MB/fold, train %.2fs/fold, match %.2fms/digit, wall %.1fs | %v",
            opts.mode, f64(total.correct) * 100 / f64(total.tested), total.correct, total.tested, f64(total.top3) * 100 / f64(total.tested), total.no_result,
            total.cells / opts.folds, total.peak_mb, total.train_sec / f64(opts.folds), total.match_sec * 1000 / f64(total.tested),
            time.duration_seconds(time.tick_since(start)), options__summary(&opts),
        )
    }

    options__summary :: proc(o: ^Options) -> string {
        return fmt.tprintf(
            "deform=%v/grid %v/ld %v/ls %v/cands %v/alpha %v strokes=%v/damp %v/prefix %v pool=%v/level %v/decay %v few_shot=%v proto=%v/shift %v/threshold %v/train %v deskew=%v contour=%v/only %v/steps %v/damp %v/fuzzy %v/boost %v dirs=%v/%v/steps %v/damp %v/fuzzy %v idm_mu=%v/%v/%v idf=%v purity=%v learn=%v/%v/%v holdout=%v stop_save=%v bp=%v vp_bp=%v n_bp=%v scoring=%v results=%v steps=%v fuzzy=%v null_damping=%v blur=%v shift=%v match_shift=%v link_layers=%v link_skip=%v link_level=%v stop=%v link_frame=%v no_seq_link=%v per_sample=%v retry=%v",
            o.deform, o.deform_grid, o.deform_lambda_d, o.deform_lambda_s, o.deform_cands, o.deform_alpha, o.strokes, o.stroke_damping, o.stroke_prefix, o.pool, o.pool_level, o.pool_decay, o.few_shot, o.proto, o.proto_shift, o.proto_threshold, o.proto_train, o.deskew, o.contour, o.contour_only, o.contour_steps, o.contour_damping, o.contour_fuzzy, o.contour_boost, o.dirs, o.dir_only, o.dir_steps, o.dir_damping, o.dir_fuzzy, o.idm_mu_a, o.idm_mu_b, o.idm_mu_c, o.idf, o.purity, o.learn_epochs, o.learn_rate, o.learn_mode, o.holdout, o.stop_save, o.bp, o.vp_bp, o.n_bp, o.scoring, o.results, o.steps, o.fuzzy, o.null_damping, o.blur, o.shift, o.match_shift, o.link_layers, o.link_skip, o.link_level, o.stop, o.link_frame, o.no_seq_link, o.per_sample, o.retry,
        )
    }
