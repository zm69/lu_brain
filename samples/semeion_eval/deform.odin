/*
    2026 (c) Zaya, https://github.com/zm69

    Top-down restore and deform: does the brain's memory of a digit, bent to fit the input, tell
    the classes apart better than bottom-up patch voting?

        1. restore: the cells linked to a label (an ideal digit saved with -proto-train, or a training
           sample) are walked down to the VP cells (Restore_Wave), giving the stored image back
        2. deform: the template is warped by a smooth displacement field: displacements (u, v) on a
           G x G grid of control points, bilinearly interpolated to every pixel
        3. fit: E = sum (warped template - input)^2 + lambda_d * sum (u^2 + v^2)
                    + lambda_s * sum over neighbouring control points ((u_i - u_j)^2 + (v_i - v_j)^2)
           minimized by coordinate descent (steps 1, 0.5, 0.25 px, |u|, |v| <= DEFORM__MAX_SHIFT).
           The rigid control allows one global integer shift within +-2 px and nothing else.

    The input is quantized into the brain's value steps, so it is compared in the same terms as the
    restored template.

    Variants:
        ideal rigid / deform     class of the best fitting ideal digit
        rerank rigid / deform    the brain's best `deform_cands` distinct samples, restored, best fit wins
        knn cands deform         the same with kNN's nearest samples as candidates (is the brain needed?)
        fuse ideal               brain class scores (top-5 vote / best) + a * (E_min / E_class) of the ideals
*/
package semeion_eval

// Core
    import "core:math"

// Lu
    import lu "../../src"

///////////////////////////////////////////////////////////////////////////////
// Defines

    DEFORM__GRID_MAX :: 5
    DEFORM__MAX_SHIFT :: 3.0
    DEFORM__RIGID_SHIFT :: 2

    Deform_Field :: struct {
        g: int,
        u: [DEFORM__GRID_MAX * DEFORM__GRID_MAX]f64,
        v: [DEFORM__GRID_MAX * DEFORM__GRID_MAX]f64,
    }

    Deform_Params :: struct {
        grid: int,
        lambda_d: f64,
        lambda_s: f64,
    }

///////////////////////////////////////////////////////////////////////////////
// Warp and fit

    // Template value at a fractional position, bilinear; 0 outside the image.
    @(private="file")
    deform__sample :: #force_inline proc(t: ^Pixels, x, y: f64) -> f64 {
        x0, y0 := int(math.floor(x)), int(math.floor(y))
        fx, fy := x - f64(x0), y - f64(y0)

        at :: #force_inline proc(t: ^Pixels, x, y: int) -> f64 {
            if x < 0 || y < 0 || x >= DIGIT__W || y >= DIGIT__H do return 0
            return t[y * DIGIT__W + x]
        }

        return (at(t, x0, y0) * (1 - fx) + at(t, x0 + 1, y0) * fx) * (1 - fy) +
               (at(t, x0, y0 + 1) * (1 - fx) + at(t, x0 + 1, y0 + 1) * fx) * fy
    }

    // Displacement of a pixel: control points sit at (DIGIT__W - 1) * i / (g - 1).
    @(private="file")
    deform__displacement :: #force_inline proc(f: ^Deform_Field, x, y: int) -> (u, v: f64) {
        if f.g == 1 do return f.u[0], f.v[0]

        gx := f64(x) * f64(f.g - 1) / f64(DIGIT__W - 1)
        gy := f64(y) * f64(f.g - 1) / f64(DIGIT__H - 1)
        i0, j0 := min(int(gx), f.g - 2), min(int(gy), f.g - 2)
        ax, ay := gx - f64(i0), gy - f64(j0)

        k00, k10 := j0 * f.g + i0, j0 * f.g + i0 + 1
        k01, k11 := (j0 + 1) * f.g + i0, (j0 + 1) * f.g + i0 + 1

        u = (f.u[k00] * (1 - ax) + f.u[k10] * ax) * (1 - ay) + (f.u[k01] * (1 - ax) + f.u[k11] * ax) * ay
        v = (f.v[k00] * (1 - ax) + f.v[k10] * ax) * (1 - ay) + (f.v[k01] * (1 - ax) + f.v[k11] * ax) * ay
        return
    }

    deform__energy :: proc(t, input: ^Pixels, f: ^Deform_Field, p: ^Deform_Params) -> (e: f64) {
        for y in 0..<DIGIT__H {
            for x in 0..<DIGIT__W {
                u, v := deform__displacement(f, x, y)
                diff := deform__sample(t, f64(x) + u, f64(y) + v) - input[y * DIGIT__W + x]
                e += diff * diff
            }
        }

        n := f.g * f.g
        for k in 0..<n do e += p.lambda_d * (f.u[k] * f.u[k] + f.v[k] * f.v[k])

        for j in 0..<f.g {
            for i in 0..<f.g {
                k := j * f.g + i
                if i + 1 < f.g {
                    du, dv := f.u[k] - f.u[k + 1], f.v[k] - f.v[k + 1]
                    e += p.lambda_s * (du * du + dv * dv)
                }
                if j + 1 < f.g {
                    du, dv := f.u[k] - f.u[k + f.g], f.v[k] - f.v[k + f.g]
                    e += p.lambda_s * (du * du + dv * dv)
                }
            }
        }
        return
    }

    // Smallest energy of the smooth warp, started from the best rigid shift.
    deform__fit :: proc(t, input: ^Pixels, p: ^Deform_Params) -> f64 {
        rigid_e, rx, ry := deform__fit_rigid(t, input)

        f := Deform_Field{ g = p.grid }
        n := f.g * f.g
        for k in 0..<n do f.u[k], f.v[k] = f64(rx), f64(ry)

        best := deform__energy(t, input, &f, p)
        _ = rigid_e

        for step in ([]f64{ 1, 0.5, 0.25 }) {
            for improved := true; improved; {
                improved = false
                for k in 0..<n {
                    for axis in 0..<2 {
                        param := axis == 0 ? &f.u[k] : &f.v[k]
                        for dir in ([]f64{ -1, 1 }) {
                            old := param^
                            param^ = clamp(old + dir * step, -DEFORM__MAX_SHIFT, DEFORM__MAX_SHIFT)
                            if param^ == old do continue

                            e := deform__energy(t, input, &f, p)
                            if e < best - 1e-12 {
                                best = e
                                improved = true
                                break
                            }
                            param^ = old
                        }
                    }
                }
            }
        }
        return best
    }

    // Sum of squared differences at the best integer shift within +-DEFORM__RIGID_SHIFT.
    deform__fit_rigid :: proc(t, input: ^Pixels) -> (best: f64, bx, by: int) {
        best = max(f64)
        for dy in -DEFORM__RIGID_SHIFT..=DEFORM__RIGID_SHIFT {
            for dx in -DEFORM__RIGID_SHIFT..=DEFORM__RIGID_SHIFT {
                e: f64
                for y in 0..<DIGIT__H {
                    for x in 0..<DIGIT__W {
                        sx, sy := x + dx, y + dy
                        tv: f64 = 0
                        if sx >= 0 && sy >= 0 && sx < DIGIT__W && sy < DIGIT__H do tv = t[sy * DIGIT__W + sx]
                        diff := tv - input[y * DIGIT__W + x]
                        e += diff * diff
                    }
                }
                if e < best do best, bx, by = e, dx, dy
            }
        }
        return
    }

///////////////////////////////////////////////////////////////////////////////
// Restore

    // The stored image of a label, read back from the brain; false if nothing was restored.
    deform__restore :: proc(h: ^Hybrid_Brain, label: int) -> (t: Pixels, ok: bool) {
        if lu.restore_from_label(&h.restore_wave, label) != nil do return
        values := lu.restore_values(&h.restore_wave)
        if values == nil do return
        for i in 0..<DIGIT__PIXEL_COUNT do t[i] = values[i]
        return t, true
    }

    // The input in the brain's value steps (what a VP cell would store for it).
    deform__quantize :: proc(h: ^Hybrid_Brain, p: ^Pixels) -> (q: Pixels) {
        steps := h.eval.opts.steps
        step := 1.0 / f64(steps)
        for v, i in p {
            if v < step do continue
            ix := min(int(math.floor(v / step)), steps - 1)
            q[i] = f64(ix) * step
        }
        return
    }

///////////////////////////////////////////////////////////////////////////////
// Variants

    // knn_cands: kNN's nearest training samples, best first (control: candidates without the brain).
    deform__variants :: proc(h: ^Hybrid_Brain, d: ^Digit, combined: []Candidate, knn_cands: []int, r: ^Fold_Result) {
        eval := h.eval
        opts := &eval.opts
        params := Deform_Params{ grid = opts.deform_grid, lambda_d = opts.deform_lambda_d, lambda_s = opts.deform_lambda_s }
        input := deform__quantize(h, &d.pixels)
        name := d.name

        // ideals, restored once per fold
        rigid_c, deform_c: [DIGIT__VALUE_COUNT]f64
        for &e in rigid_c do e = max(f64)
        for &e in deform_c do e = max(f64)
        for &t, k in h.ideal_templates {
            if !h.ideal_ok[k] do continue
            class := PROTOTYPES[k].class
            e, _, _ := deform__fit_rigid(&t, &input)
            rigid_c[class] = min(rigid_c[class], e)
            deform_c[class] = min(deform_c[class], deform__fit(&t, &input, &params))
        }

        argmin :: proc(e: ^[DIGIT__VALUE_COUNT]f64) -> (best: int) {
            for c in 1..<DIGIT__VALUE_COUNT do if e[c] < e[best] do best = c
            return
        }
        if argmin(&rigid_c) == name do r.variants[.Deform_Ideal_Rigid] += 1
        if argmin(&deform_c) == name do r.variants[.Deform_Ideal] += 1

        // brain candidates, restored and fitted
        best_rigid, best_deform := max(f64), max(f64)
        rigid_class, deform_class := -1, -1
        seen := make([dynamic]int, 0, opts.deform_cands, context.temp_allocator)
        for c in combined {
            if len(seen) >= opts.deform_cands do break
            if c.sample >= len(eval.digits) do continue
            dup := false
            for s in seen do if s == c.sample { dup = true; break }
            if dup do continue
            append(&seen, c.sample)

            t, ok := deform__restore(h, c.sample)
            if !ok do continue

            class := eval.digits[c.sample].name
            e, _, _ := deform__fit_rigid(&t, &input)
            if e < best_rigid do best_rigid, rigid_class = e, class
            e = deform__fit(&t, &input, &params)
            if e < best_deform do best_deform, deform_class = e, class
        }
        if rigid_class == name do r.variants[.Deform_Rerank_Rigid] += 1
        if deform_class == name do r.variants[.Deform_Rerank] += 1

        // same fit on kNN's candidates (templates restored from the brain all the same)
        best_knn, knn_class := max(f64), -1
        for sample in knn_cands {
            t, ok := deform__restore(h, sample)
            if !ok do continue
            e := deform__fit(&t, &input, &params)
            if e < best_knn do best_knn, knn_class = e, eval.digits[sample].name
        }
        if knn_class == name do r.variants[.Deform_Knn] += 1

        // brain class scores + ideal fit
        samples, weights := hybrid__top(combined)
        b_scores, _ := vote_scores(eval, samples, weights)
        b_best: f64
        for b in b_scores do b_best = max(b_best, b)
        e_min := deform_c[argmin(&deform_c)]

        fused, fused_value := -1, min(f64)
        for c in 0..<DIGIT__VALUE_COUNT {
            value := (b_best > 0 ? b_scores[c] / b_best : 0) + opts.deform_alpha * (deform_c[c] > 0 ? e_min / deform_c[c] : 1)
            if value > fused_value do fused, fused_value = c, value
        }
        if fused == name do r.variants[.Deform_Fuse] += 1

        brain_class := hybrid__vote_top(eval, combined)
        if brain_class != name && fused == name do r.variants[.Deform_Fixed] += 1
        if brain_class == name && fused != name do r.variants[.Deform_Broken] += 1
    }
