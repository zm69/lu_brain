/*
    2026 (c) Zaya, https://github.com/zm69

    Stroke sequences: a digit is learned as the order it is drawn in, not as one still image.

    Lu_Brain learns from the difference between two consecutive blocks. A digit pushed as
    blank -> segment 1 -> segments 1+2 -> ... -> all K segments makes every save step store only the
    newly drawn segment. Its level-1 patches are linked to the label (sample, k), so the net knows
    "what the k-th part of this sample's drawing looks like".

    Semeion has no pen data, so the drawing order is reconstructed:
        1. ink = raw (deskewed, unblurred) pixels >= threshold, thinned to a 1 px skeleton (Zhang-Suen)
        2. the skeleton is walked: start at the top-most (then left-most) end point, keep going in
           the straightest direction, jump to the next start when stuck
        3. the walk is cut into K equally long segments; every ink pixel takes the segment of the
           nearest skeleton pixel (breadth-first through the ink)

    Matching traces the test digit the same way and matches it step by step. For a training sample:
        aligned    sum over k of the match of test step k with the sample's segment k
        slack      the same, segment k-1..k+1 (writers differ in where a segment starts)
        unordered  the same, any segment (order ignored: control for "segmenting alone")
    with the best of the +-match_shift offsets, and the class voted over the 5 best samples.
*/
package semeion_eval

// Core
    import "core:fmt"
    import "core:slice"

// Lu
    import lu "../../src"

///////////////////////////////////////////////////////////////////////////////
// Defines

    STROKES__MAX :: 8
    STROKES__RESULTS :: 200 // results kept per match step

    Stroke_Map :: [DIGIT__PIXEL_COUNT]i8 // segment per pixel, -1 = background

///////////////////////////////////////////////////////////////////////////////
// Skeleton (Zhang-Suen thinning)

    @(private="file")
    stroke__at :: #force_inline proc(m: ^[DIGIT__PIXEL_COUNT]bool, x, y: int) -> bool {
        if x < 0 || y < 0 || x >= DIGIT__W || y >= DIGIT__H do return false
        return m[y * DIGIT__W + x]
    }

    // 8 neighbours clockwise from north: N, NE, E, SE, S, SW, W, NW
    @(private="file")
    STROKE__DX := [8]int{ 0, 1, 1, 1, 0, -1, -1, -1 }
    @(private="file")
    STROKE__DY := [8]int{ -1, -1, 0, 1, 1, 1, 0, -1 }

    strokes__skeleton :: proc(ink: ^[DIGIT__PIXEL_COUNT]bool) -> (sk: [DIGIT__PIXEL_COUNT]bool) {
        sk = ink^
        remove: [dynamic]int
        defer delete(remove)

        for changed := true; changed; {
            changed = false
            for pass in 0..<2 {
                clear(&remove)
                for y in 0..<DIGIT__H {
                    for x in 0..<DIGIT__W {
                        if !sk[y * DIGIT__W + x] do continue

                        p: [8]bool
                        b := 0
                        for k in 0..<8 {
                            p[k] = stroke__at(&sk, x + STROKE__DX[k], y + STROKE__DY[k])
                            if p[k] do b += 1
                        }
                        if b < 2 || b > 6 do continue

                        a := 0 // 0 -> 1 transitions around the pixel
                        for k in 0..<8 do if !p[k] && p[(k + 1) % 8] do a += 1
                        if a != 1 do continue

                        // N = 0, E = 2, S = 4, W = 6
                        if pass == 0 {
                            if p[0] && p[2] && p[4] do continue
                            if p[2] && p[4] && p[6] do continue
                        } else {
                            if p[0] && p[2] && p[6] do continue
                            if p[0] && p[4] && p[6] do continue
                        }
                        append(&remove, y * DIGIT__W + x)
                    }
                }
                for ix in remove do sk[ix] = false
                if len(remove) > 0 do changed = true
            }
        }
        return
    }

///////////////////////////////////////////////////////////////////////////////
// Trace

    // Unvisited skeleton neighbours of a pixel.
    @(private="file")
    stroke__free_degree :: proc(sk, visited: ^[DIGIT__PIXEL_COUNT]bool, x, y: int) -> (n: int) {
        for k in 0..<8 {
            nx, ny := x + STROKE__DX[k], y + STROKE__DY[k]
            if stroke__at(sk, nx, ny) && !visited[ny * DIGIT__W + nx] do n += 1
        }
        return
    }

    // Drawing order of the skeleton pixels, see the file header.
    strokes__walk :: proc(sk: ^[DIGIT__PIXEL_COUNT]bool, path: ^[dynamic]int) {
        visited: [DIGIT__PIXEL_COUNT]bool

        for {
            // next start: the top-most, left-most free end point, else the top-most, left-most pixel
            start, start_end := -1, false
            for ix in 0..<DIGIT__PIXEL_COUNT {
                if !sk[ix] || visited[ix] do continue
                is_end := stroke__free_degree(sk, &visited, ix % DIGIT__W, ix / DIGIT__W) <= 1
                if start < 0 || (is_end && !start_end) {
                    start, start_end = ix, is_end
                }
            }
            if start < 0 do return

            x, y := start % DIGIT__W, start / DIGIT__W
            dx, dy := 0, 0
            for {
                visited[y * DIGIT__W + x] = true
                append(path, y * DIGIT__W + x)

                // straightest free neighbour; 4-neighbours before diagonals, then clockwise order
                best, best_score := -1, min(int)
                for k in 0..<8 {
                    nx, ny := x + STROKE__DX[k], y + STROKE__DY[k]
                    if !stroke__at(sk, nx, ny) || visited[ny * DIGIT__W + nx] do continue

                    score := (dx * STROKE__DX[k] + dy * STROKE__DY[k]) * 4
                    if k % 2 == 0 do score += 1
                    if best < 0 || score > best_score do best, best_score = k, score
                }
                if best < 0 do break

                dx, dy = STROKE__DX[best], STROKE__DY[best]
                x, y = x + dx, y + dy
            }
        }
    }

    // Segment (0..k-1) of every ink pixel, -1 for background.
    strokes__trace :: proc(raw: ^Pixels, k: int, threshold: f64) -> (m: Stroke_Map) {
        for &s in m do s = -1

        ink: [DIGIT__PIXEL_COUNT]bool
        for v, i in raw do ink[i] = v >= threshold

        sk := strokes__skeleton(&ink)
        path := make([dynamic]int, 0, DIGIT__PIXEL_COUNT, context.temp_allocator)
        strokes__walk(&sk, &path)
        if len(path) == 0 do return

        // skeleton pixels by position along the walk, then breadth-first through the ink
        queue := make([dynamic]int, 0, DIGIT__PIXEL_COUNT, context.temp_allocator)
        for ix, i in path {
            m[ix] = i8(i * k / len(path))
            append(&queue, ix)
        }
        for head := 0; head < len(queue); head += 1 {
            ix := queue[head]
            x, y := ix % DIGIT__W, ix / DIGIT__W
            for d in 0..<8 {
                nx, ny := x + STROKE__DX[d], y + STROKE__DY[d]
                if !stroke__at(&ink, nx, ny) do continue
                nix := ny * DIGIT__W + nx
                if m[nix] >= 0 do continue
                m[nix] = m[ix]
                append(&queue, nix)
            }
        }
        return
    }

    // Cumulative frames: frame j holds the raw pixels of segments 0..j, blurred like the still digits.
    strokes__frames :: proc(raw: ^Pixels, m: ^Stroke_Map, k, blur: int, allocator := context.allocator) -> [][]lu.Value {
        frames := make([][]lu.Value, k, allocator)
        for j in 0..<k {
            p: Pixels
            for v, i in raw do if m[i] >= 0 && int(m[i]) <= j do p[i] = v
            if blur > 0 do p = pixels__blur(&p, blur)

            frames[j] = make([]lu.Value, DIGIT__PIXEL_COUNT, allocator)
            copy(frames[j], p[:])
        }
        return frames
    }

    strokes__show :: proc(digits: []Digit, k: int, threshold: f64) {
        for class in 0..<DIGIT__VALUE_COUNT {
            shown := 0
            maps: [6]Stroke_Map
            for &d in digits {
                if d.name != class do continue
                maps[shown] = strokes__trace(&d.raw, k, threshold)
                shown += 1
                if shown == len(maps) do break
            }

            fmt.printfln("\nclass %v (segments 1..%v in drawing order)", class, k)
            for y in 0..<DIGIT__H {
                for s in 0..<shown {
                    for x in 0..<DIGIT__W {
                        v := maps[s][y * DIGIT__W + x]
                        fmt.print(v < 0 ? "." : fmt.tprint(v + 1))
                    }
                    fmt.print("   ")
                }
                fmt.println()
            }
            free_all(context.temp_allocator)
        }
    }

///////////////////////////////////////////////////////////////////////////////
// Stroke brain

    Stroke_Brain :: struct {
        eval: ^Eval,
        k: int,
        brain: lu.Brain,
        rec: ^lu.Rec,
        save_wave: lu.Save_Wave,
        match_wave: lu.Match_Wave,
    }

    stroke_brain__init :: proc(self: ^Stroke_Brain, eval: ^Eval, train: []bool) -> lu.Error {
        opts := &eval.opts
        self.eval = eval
        self.k = opts.strokes

        config := lu.CONFIGS[.Semeion_Tuned]
        config.la_labels_size = len(eval.digits) * self.k
        config.w_match_sig_breakpoint = opts.bp
        config.w_match_results_size = STROKES__RESULTS
        config.w_match_idf_power = opts.idf
        config.s_vp_parent_breakpoint = opts.vp_bp
        config.s_parent_breakpoint = opts.n_bp

        rec_config := lu.REC_CONFIGS[.Semeion_Tuned]
        rec_config.comp_config.p_neu_size = opts.steps
        rec_config.comp_config.p_fuzzy_radius = opts.fuzzy
        rec_config.comp_config.p_null_damping = opts.stroke_damping

        lu.brain_init(&self.brain, config) or_return
        self.rec = lu.add_rec(&self.brain, DIGIT__W, DIGIT__H, 1, rec_config) or_return
        lu.build(&self.brain) or_return

        lu.save_wave_init(&self.save_wave, &self.brain) or_return
        lu.match_wave_init(&self.match_wave, &self.brain) or_return

        for &d, i in eval.digits {
            if !train[i] do continue

            stroke_brain__push(self, &self.save_wave, &d) or_return

            lu.save_step(&self.save_wave) or_return // blank: collect only
            for j in 0..<self.k {
                if self.eval.opts.stroke_prefix && j > 0 do lu.save_step(&self.save_wave) or_return // blank
                lu.save_step(&self.save_wave) or_return
                // a segment that adds no ink still links the "no change" patches
                lu.link_level_to_label(&self.save_wave, self.rec, 1, i * self.k + j) or_return
            }
            lu.save(&self.save_wave) or_return // nothing left, resets the pushed data
        }

        return nil
    }

    // blank, frame 1, frame 2, ...: every step is the new segment. With -stroke-prefix a blank goes
    // before every frame, so every step is the whole drawing so far.
    stroke_brain__push :: proc(self: ^Stroke_Brain, wave: ^lu.Data_Wave, d: ^Digit) -> lu.Error {
        for f, j in d.stroke_frames {
            if j == 0 || self.eval.opts.stroke_prefix {
                lu.data_wave__push(wave, self.rec, BLANK_PIXELS[:], DIGIT__W, DIGIT__H, 1) or_return
            }
            lu.data_wave__push(wave, self.rec, f, DIGIT__W, DIGIT__H, 1) or_return
        }
        return nil
    }

    stroke_brain__terminate :: proc(self: ^Stroke_Brain) {
        lu.match_wave_terminate(&self.match_wave)
        lu.save_wave_terminate(&self.save_wave)
        lu.brain_terminate(&self.brain)
    }

    Stroke_Variant :: enum {
        Aligned,
        Slack,
        Unordered,
    }

    Stroke_Score :: struct {
        sample: int,
        score: [Stroke_Variant]f64,
    }

    // Per training sample: the best score of every variant over the offsets, unsorted.
    stroke_brain__match :: proc(self: ^Stroke_Brain, d: ^Digit) -> (scores: [dynamic]Stroke_Score, err: lu.Error) {
        k := self.k
        shift := self.eval.opts.match_shift
        scores = make([dynamic]Stroke_Score, 0, 256, context.temp_allocator)
        index := make(map[int]int, 256, context.temp_allocator) // sample -> scores index

        Acc :: [STROKES__MAX][STROKES__MAX]f64 // [test step][sample segment]
        accs := make(map[int]Acc, 256, context.temp_allocator)

        for dy in -shift..=shift {
            for dx in -shift..=shift {
                clear(&accs)
                lu.set_dest_start_pos(self.rec, dx, dy)

                stroke_brain__push(self, &self.match_wave, d) or_return

                lu.match_step(&self.match_wave) or_return
                for step in 0..<k {
                    if self.eval.opts.stroke_prefix && step > 0 do lu.match_step(&self.match_wave) or_return // blank
                    lu.match_step(&self.match_wave) or_return
                    for res in lu.match_results(&self.match_wave) {
                        sample, seg := res.id / k, res.id % k
                        acc := accs[sample] or_else Acc{}
                        acc[step][seg] = max(acc[step][seg], f64(res.sig))
                        accs[sample] = acc
                    }
                }
                lu.match(&self.match_wave) or_return // nothing left, resets the pushed data

                for sample, &acc in accs {
                    s: [Stroke_Variant]f64
                    for step in 0..<k {
                        s[.Aligned] += acc[step][step]
                        slack, any: f64
                        for seg in 0..<k {
                            if abs(seg - step) <= 1 do slack = max(slack, acc[step][seg])
                            any = max(any, acc[step][seg])
                        }
                        s[.Slack] += slack
                        s[.Unordered] += any
                    }

                    ix, ok := index[sample]
                    if !ok {
                        ix = len(scores)
                        index[sample] = ix
                        append(&scores, Stroke_Score{ sample = sample })
                    }
                    for v in Stroke_Variant do scores[ix].score[v] = max(scores[ix].score[v], s[v])
                }
            }
        }
        lu.set_dest_start_pos(self.rec, 0, 0)
        return
    }

    // Class voted over the 5 best samples of a variant.
    strokes__vote :: proc(eval: ^Eval, scores: []Stroke_Score, v: Stroke_Variant) -> int {
        sorted := slice.clone(scores, context.temp_allocator)
        context.user_index = int(v)
        slice.sort_by(sorted, proc(a, b: Stroke_Score) -> bool {
            v := Stroke_Variant(context.user_index)
            return a.score[v] > b.score[v]
        })

        top := sorted[:min(5, len(sorted))]
        samples := make([]int, len(top), context.temp_allocator)
        weights := make([]f64, len(top), context.temp_allocator)
        for s, i in top { samples[i], weights[i] = s.sample, s.score[v] }
        return vote(eval, samples, weights)
    }

    // Still brain + stroke slack scores, each normalized by its best, summed per sample.
    strokes__fuse :: proc(eval: ^Eval, combined: []Candidate, scores: []Stroke_Score) -> int {
        still := make(map[int]f64, 256, context.temp_allocator)
        best_still, best_seq: f64
        for c in combined {
            if c.sample >= len(eval.digits) do continue
            if c.score > (still[c.sample] or_else 0) do still[c.sample] = c.score
            best_still = max(best_still, c.score)
        }
        for s in scores do best_seq = max(best_seq, s.score[.Slack])

        fused := make([dynamic]Stroke_Score, 0, len(scores), context.temp_allocator)
        for s in scores {
            f := Stroke_Score{ sample = s.sample }
            f.score[.Slack] = (best_seq > 0 ? s.score[.Slack] / best_seq : 0) + (best_still > 0 ? (still[s.sample] or_else 0) / best_still : 0)
            append(&fused, f)
        }
        for sample, v in still {
            found := false
            for s in scores do if s.sample == sample { found = true; break }
            if !found {
                f := Stroke_Score{ sample = sample }
                f.score[.Slack] = best_still > 0 ? v / best_still : 0
                append(&fused, f)
            }
        }
        return strokes__vote(eval, fused[:], .Slack)
    }
