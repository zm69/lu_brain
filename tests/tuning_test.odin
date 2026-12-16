/*
    2026 (c) Zaya, https://github.com/zm69

    Tests for the tunable (non-C) options: save breakpoints, label scoring, fuzzy value matching.
    With default values these options reproduce the C behavior (see c_parity__test).
*/
package lu_brain__tests

// Core
    import "core:testing"

// Lu
    import lu "../src"

///////////////////////////////////////////////////////////////////////////////
// Validation

    @(test)
    tuning_validation__test :: proc(t: ^testing.T) {
        brain: lu.Brain

        config := lu.CONFIGS[.Default]
        config.s_parent_breakpoint = 0
        testing.expect_value(t, lu.brain_init(&brain, config), lu.Error(lu.API_Error.Invalid_Config))

        config = lu.CONFIGS[.Default]
        config.s_vp_parent_breakpoint = 1.5
        testing.expect_value(t, lu.brain_init(&brain, config), lu.Error(lu.API_Error.Invalid_Config))

        testing.expect(t, lu.brain_init(&brain, lu.CONFIGS[.Default]) == nil)
        defer testing.expect(t, lu.brain_terminate(&brain) == nil)

        rec_config := lu.REC_CONFIGS[.Mono1_Image]
        rec_config.comp_config.p_null_damping = 2
        _, err := lu.add_rec(&brain, 3, 3, 1, rec_config)
        testing.expect_value(t, err, lu.Error(lu.API_Error.Invalid_Config))

        rec_config = lu.REC_CONFIGS[.Mono1_Image]
        rec_config.comp_config.p_fuzzy_radius = -1
        _, err = lu.add_rec(&brain, 3, 3, 1, rec_config)
        testing.expect_value(t, err, lu.Error(lu.API_Error.Invalid_Config))
    }

    @(test)
    set_match_sig_breakpoint__test :: proc(t: ^testing.T) {
        f: Fixture
        fixture__init(t, &f, lu.CONFIGS[.Default], 3, 5, 1)
        defer fixture__terminate(t, &f)

        m_wave: lu.Match_Wave
        testing.expect(t, lu.match_wave_init(&m_wave, &f.brain) == nil)
        defer testing.expect(t, lu.match_wave_terminate(&m_wave) == nil)

        testing.expect(t, lu.set_match_sig_breakpoint(&m_wave, 0.3) == nil)
        testing.expect_value(t, m_wave.processor.sig_breakpoint, 0.3)
        testing.expect_value(t, lu.set_match_sig_breakpoint(&m_wave, 0), lu.Error(lu.API_Error.Invalid_Argument))
    }

///////////////////////////////////////////////////////////////////////////////
// Label scoring

    // Saves every digit and links its label to the seq top cell and to the frame layer cell, so an
    // exact match receives two signals per label.
    @(private="file")
    scoring__match_digit_3 :: proc(t: ^testing.T, scoring: lu.Label_Scoring) -> (results: [dynamic]lu.Label) {
        config := lu.CONFIGS[.Default]
        config.w_match_label_scoring = scoring

        f: Fixture
        fixture__init(t, &f, config, 3, 5, 1)
        defer fixture__terminate(t, &f)

        frame_area_ix := lu.s__get_area_by_tag(&f.brain.s, .Frame).area_ix

        s_wave: lu.Save_Wave
        testing.expect(t, lu.save_wave_init(&s_wave, &f.brain) == nil)
        defer testing.expect(t, lu.save_wave_terminate(&s_wave) == nil)

        for &digit, i in DIGITS_3X5 {
            save_pattern(t, &s_wave, f.rec, BLANK_3X5[:], digit[:], 3, 5, DIGIT_LABELS[i])
            _, err := lu.link_to_label(&s_wave, frame_area_ix, 0, 0, 0, DIGIT_LABELS[i])
            testing.expect(t, err == nil)
        }

        m_wave: lu.Match_Wave
        testing.expect(t, lu.match_wave_init(&m_wave, &f.brain) == nil)
        defer testing.expect(t, lu.match_wave_terminate(&m_wave) == nil)

        for label in match_pattern(t, &m_wave, f.rec, BLANK_3X5[:], DIGITS_3X5[3][:], 3, 5) do append(&results, label)
        return
    }

    @(test)
    label_scoring__test :: proc(t: ^testing.T) {
        max_results := scoring__match_digit_3(t, .Max)
        defer delete(max_results)
        sum_results := scoring__match_digit_3(t, .Sum)
        defer delete(sum_results)
        mean_results := scoring__match_digit_3(t, .Mean)
        defer delete(mean_results)

        testing.expect_value(t, top_label(max_results[:]), 3)
        testing.expect_value(t, top_label(sum_results[:]), 3)
        testing.expect_value(t, top_label(mean_results[:]), 3)

        if len(max_results) > 0 && len(sum_results) > 0 && len(mean_results) > 0 {
            // two linked cells both fire fully for an exact match
            testing.expect_value(t, max_results[0].sig, 1.0)
            testing.expect_value(t, sum_results[0].sig, 2.0)
            testing.expect_value(t, mean_results[0].sig, 1.0)
            testing.expect_value(t, sum_results[0].sig_received_count, 2)
        }
    }

///////////////////////////////////////////////////////////////////////////////
// Fuzzy value matching

    // Saves a grayscale pattern, then matches a copy where one pixel moved to the neighbouring value
    // step. Returns the fired cell count and the results.
    @(private="file")
    fuzzy__match :: proc(t: ^testing.T, fuzzy_radius: int) -> (fired: int, top: int) {
        rec_config := lu.Rec_Config{ comp_config = { v_min = 0, v_max = 1, v_neu_size = 4, p_neu_size = 4, p_fuzzy_radius = fuzzy_radius } }

        f: Fixture
        fixture__init(t, &f, lu.CONFIGS[.Default], 3, 3, 1, rec_config)
        defer fixture__terminate(t, &f)

        blank := [9]lu.Value{}
        saved := [9]lu.Value{
            0.9, 0.9, 0,
            0.9, 0.9, 0,
            0,   0,   0,
        }
        // top-left pixel is one step lower
        probe := [9]lu.Value{
            0.6, 0.9, 0,
            0.9, 0.9, 0,
            0,   0,   0,
        }

        s_wave: lu.Save_Wave
        testing.expect(t, lu.save_wave_init(&s_wave, &f.brain) == nil)
        defer testing.expect(t, lu.save_wave_terminate(&s_wave) == nil)
        save_pattern(t, &s_wave, f.rec, blank[:], saved[:], 3, 3, 7)

        m_wave: lu.Match_Wave
        testing.expect(t, lu.match_wave_init(&m_wave, &f.brain) == nil)
        defer testing.expect(t, lu.match_wave_terminate(&m_wave) == nil)

        results := match_pattern(t, &m_wave, f.rec, blank[:], probe[:], 3, 3)
        return lu.fired_cells_count(&m_wave), top_label(results)
    }

    @(test)
    fuzzy_matching__test :: proc(t: ^testing.T) {
        fired_exact, _ := fuzzy__match(t, 0)
        fired_fuzzy, top_fuzzy := fuzzy__match(t, 1)

        // the neighbouring value step now contributes a partial signal
        testing.expect(t, fired_fuzzy > fired_exact)
        testing.expect_value(t, top_fuzzy, 7)
    }

///////////////////////////////////////////////////////////////////////////////
// Match propagation limit

    @(test)
    match_max_level__test :: proc(t: ^testing.T) {
        config := lu.CONFIGS[.Default]
        config.w_match_max_level = 1

        f: Fixture
        fixture__init(t, &f, config, 3, 5, 1)
        defer fixture__terminate(t, &f)

        rec_area := lu.s__get_rec_area(&f.brain.s, 0)

        // level 1 = first N layer above the rec base
        level_1_ix := -1
        for layer, li in rec_area.layers {
            if n, ok := layer.(^lu.S_Layer_N); ok && n.level == 1 do level_1_ix = li
        }
        testing.expect(t, level_1_ix > 0)

        s_wave: lu.Save_Wave
        testing.expect(t, lu.save_wave_init(&s_wave, &f.brain) == nil)
        defer testing.expect(t, lu.save_wave_terminate(&s_wave) == nil)

        // digit 0 is linked at the top (seq) only, digit 1 at level 1 only
        save_pattern(t, &s_wave, f.rec, BLANK_3X5[:], DIGITS_3X5[0][:], 3, 5, 0)

        testing.expect(t, lu.push(&s_wave, f.rec, BLANK_3X5[:], 3, 5, 1) == nil)
        testing.expect(t, lu.push(&s_wave, f.rec, DIGITS_3X5[1][:], 3, 5, 1) == nil)
        testing.expect(t, lu.save(&s_wave) == nil)
        _, err := lu.link_to_label(&s_wave, rec_area.area_ix, level_1_ix, 0, 0, 1)
        testing.expect(t, err == nil)

        m_wave: lu.Match_Wave
        testing.expect(t, lu.match_wave_init(&m_wave, &f.brain) == nil)
        defer testing.expect(t, lu.match_wave_terminate(&m_wave) == nil)

        // the seq top is never reached
        testing.expect_value(t, len(match_pattern(t, &m_wave, f.rec, BLANK_3X5[:], DIGITS_3X5[0][:], 3, 5)), 0)

        // level 1 labels still fire
        testing.expect_value(t, top_label(match_pattern(t, &m_wave, f.rec, BLANK_3X5[:], DIGITS_3X5[1][:], 3, 5)), 1)

        // validation
        config.w_match_max_level = -1
        brain: lu.Brain
        testing.expect_value(t, lu.brain_init(&brain, config), lu.Error(lu.API_Error.Invalid_Config))
    }

///////////////////////////////////////////////////////////////////////////////
// link_level_to_label

    @(test)
    link_level_to_label__test :: proc(t: ^testing.T) {
        f: Fixture
        fixture__init(t, &f, lu.CONFIGS[.Default], 3, 5, 1)
        defer fixture__terminate(t, &f)

        s_wave: lu.Save_Wave
        testing.expect(t, lu.save_wave_init(&s_wave, &f.brain) == nil)
        defer testing.expect(t, lu.save_wave_terminate(&s_wave) == nil)

        testing.expect(t, lu.push(&s_wave, f.rec, BLANK_3X5[:], 3, 5, 1) == nil)
        testing.expect(t, lu.push(&s_wave, f.rec, DIGITS_3X5[0][:], 3, 5, 1) == nil)
        testing.expect(t, lu.save(&s_wave) == nil)

        // level 1 of a 3x5 rec is 2x4
        linked, err := lu.link_level_to_label(&s_wave, f.rec, 1, 0)
        testing.expect(t, err == nil)
        testing.expect_value(t, linked, 2 * 4)
        testing.expect_value(t, f.brain.la_column.cells[0].children_count, 2 * 4)

        _, err = lu.link_level_to_label(&s_wave, f.rec, 99, 0)
        testing.expect_value(t, err, lu.Error(lu.API_Error.Invalid_Argument))
    }

///////////////////////////////////////////////////////////////////////////////
// Save limit

    @(test)
    save_max_level__test :: proc(t: ^testing.T) {
        cells_full: int
        {
            f: Fixture
            fixture__init(t, &f, lu.CONFIGS[.Default], 3, 5, 1)
            defer fixture__terminate(t, &f)

            s_wave: lu.Save_Wave
            defer testing.expect(t, lu.save_wave_terminate(&s_wave) == nil)
            save_all_digits(t, &f, &s_wave)
            cells_full = lu.get_net_stats(&f.brain).cells_count
        }

        config := lu.CONFIGS[.Default]
        config.s_save_max_level = 1

        f: Fixture
        fixture__init(t, &f, config, 3, 5, 1)
        defer fixture__terminate(t, &f)

        s_wave: lu.Save_Wave
        testing.expect(t, lu.save_wave_init(&s_wave, &f.brain) == nil)
        defer testing.expect(t, lu.save_wave_terminate(&s_wave) == nil)

        for &digit, i in DIGITS_3X5 {
            testing.expect(t, lu.push(&s_wave, f.rec, BLANK_3X5[:], 3, 5, 1) == nil)
            testing.expect(t, lu.push(&s_wave, f.rec, digit[:], 3, 5, 1) == nil)
            testing.expect(t, lu.save(&s_wave) == nil)

            // the seq top was never built
            _, err := lu.link_to_label(&s_wave, SEQ_AREA_IX, 0, 0, 0, DIGIT_LABELS[i])
            testing.expect_value(t, err, lu.Error(lu.API_Error.W_Cell_Not_Found))

            _, err = lu.link_level_to_label(&s_wave, f.rec, 1, DIGIT_LABELS[i])
            testing.expect(t, err == nil)
        }

        cells := lu.get_net_stats(&f.brain).cells_count
        testing.expect(t, cells > 0)
        testing.expect(t, cells < cells_full)

        // matching still works at level 1
        m_wave: lu.Match_Wave
        testing.expect(t, lu.match_wave_init(&m_wave, &f.brain) == nil)
        defer testing.expect(t, lu.match_wave_terminate(&m_wave) == nil)
        testing.expect_value(t, top_label(match_pattern(t, &m_wave, f.rec, BLANK_3X5[:], DIGITS_3X5[3][:], 3, 5)), 3)

        config.s_save_max_level = -1
        brain: lu.Brain
        testing.expect_value(t, lu.brain_init(&brain, config), lu.Error(lu.API_Error.Invalid_Config))
    }

///////////////////////////////////////////////////////////////////////////////
// Per-component rec configs (rec depth > 1)

    @(test)
    rec_comp_configs__test :: proc(t: ^testing.T) {
        rec_config := lu.REC_CONFIGS[.Mono1_Image]
        rec_config.comp_configs_count = 2
        rec_config.comp_configs[0] = rec_config.comp_config
        rec_config.comp_configs[1] = rec_config.comp_config
        rec_config.comp_configs[1].p_neu_size = 4

        testing.expect(t, lu.rec_config__get_comp_config(&rec_config, 1).p_neu_size == 4)
        testing.expect(t, lu.rec_config__get_comp_config(&rec_config, 0).p_neu_size == 2)

        f: Fixture
        fixture__init(t, &f, lu.CONFIGS[.Default], 3, 3, 2, rec_config)
        defer fixture__terminate(t, &f)

        // each component got its own value steps
        rec_area := lu.s__get_rec_area(&f.brain.s, 0)
        comp_0 := rec_area.layers[1].(^lu.S_Layer_Comp)
        comp_1 := rec_area.layers[2].(^lu.S_Layer_Comp)
        testing.expect_value(t, comp_0.p_view.comp_calc.cells_size, 2)
        testing.expect_value(t, comp_1.p_view.comp_calc.cells_size, 4)

        // a 2-channel pattern saves and matches
        blank := [18]lu.Value{}
        pattern := [18]lu.Value{
            1, 0, 0,  1, 0, 0,  1, 1, 1,                        // channel 0
            0, 0.9, 0.9,  0, 0.6, 0,  0.3, 0.3, 0,             // channel 1
        }

        s_wave: lu.Save_Wave
        testing.expect(t, lu.save_wave_init(&s_wave, &f.brain) == nil)
        defer testing.expect(t, lu.save_wave_terminate(&s_wave) == nil)
        testing.expect(t, lu.push(&s_wave, f.rec, blank[:], 3, 3, 2) == nil)
        testing.expect(t, lu.push(&s_wave, f.rec, pattern[:], 3, 3, 2) == nil)
        testing.expect(t, lu.save(&s_wave) == nil)
        _, err := lu.link_to_label(&s_wave, SEQ_AREA_IX, 0, 0, 0, 5)
        testing.expect(t, err == nil)

        m_wave: lu.Match_Wave
        testing.expect(t, lu.match_wave_init(&m_wave, &f.brain) == nil)
        defer testing.expect(t, lu.match_wave_terminate(&m_wave) == nil)
        testing.expect(t, lu.push(&m_wave, f.rec, blank[:], 3, 3, 2) == nil)
        testing.expect(t, lu.push(&m_wave, f.rec, pattern[:], 3, 3, 2) == nil)
        testing.expect(t, lu.match(&m_wave) == nil)
        testing.expect_value(t, top_label(lu.match_results(&m_wave)), 5)

        // validation
        rec_config.comp_configs[1].p_neu_size = 0
        _, err = lu.add_rec(&f.brain, 3, 3, 2, rec_config)
        testing.expect_value(t, err, lu.Error(lu.API_Error.Invalid_Config))
    }

///////////////////////////////////////////////////////////////////////////////
// Position pooling

    POOL_SAVED := [36]lu.Value{
        1, 1, 0, 0, 0, 0,
        1, 1, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 1, 1,
        0, 0, 0, 0, 1, 1,
    }

    // the second block moved one pixel left
    POOL_MOVED := [36]lu.Value{
        1, 1, 0, 0, 0, 0,
        1, 1, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0,
        0, 0, 0, 1, 1, 0,
        0, 0, 0, 1, 1, 0,
    }

    POOL_BLANK: [36]lu.Value

    // Saves POOL_SAVED with label 0 on the top rec layer (Mean scoring), returns label 0's sig for the exact and the moved input.
    pool__match :: proc(t: ^testing.T, radius: int) -> (exact, moved: lu.Value) {
        config := lu.CONFIGS[.Default]
        config.w_match_pool_radius = radius
        config.w_match_pool_min_level = 1
        config.w_match_pool_decay = 0.9
        config.w_match_label_scoring = .Mean

        f: Fixture
        fixture__init(t, &f, config, 6, 6, 1)
        defer fixture__terminate(t, &f)

        s_wave: lu.Save_Wave
        testing.expect(t, lu.save_wave_init(&s_wave, &f.brain) == nil)
        defer testing.expect(t, lu.save_wave_terminate(&s_wave) == nil)

        testing.expect(t, lu.push(&s_wave, f.rec, POOL_BLANK[:], 6, 6, 1) == nil)
        testing.expect(t, lu.push(&s_wave, f.rec, POOL_SAVED[:], 6, 6, 1) == nil)
        testing.expect(t, lu.save(&s_wave) == nil)
        linked, err := lu.link_level_to_label(&s_wave, f.rec, 4, 0) // top rec layer of a 6x6 rec, 2x2
        testing.expect(t, err == nil)
        testing.expect_value(t, linked, 4)

        m_wave: lu.Match_Wave
        testing.expect(t, lu.match_wave_init(&m_wave, &f.brain) == nil)
        defer testing.expect(t, lu.match_wave_terminate(&m_wave) == nil)

        sig_of :: proc(results: []lu.Label) -> lu.Value {
            for r in results do if r.id == 0 do return r.sig
            return 0
        }

        exact = sig_of(match_pattern(t, &m_wave, f.rec, POOL_BLANK[:], POOL_SAVED[:], 6, 6))
        moved = sig_of(match_pattern(t, &m_wave, f.rec, POOL_BLANK[:], POOL_MOVED[:], 6, 6))
        return
    }

    @(test)
    match_pool__test :: proc(t: ^testing.T) {
        exact_off, moved_off := pool__match(t, 0)
        exact_on, moved_on := pool__match(t, 1)

        // an exact input is a full match either way
        testing.expect_value(t, exact_off, 1)
        testing.expect_value(t, exact_on, 1)

        // a moved part loses the pattern without pooling, and is tolerated with it
        testing.expect(t, moved_on > moved_off)
        testing.expect(t, moved_off < 0.9)
        testing.expect(t, moved_on > 0.9)

        // validation
        config := lu.CONFIGS[.Default]
        brain: lu.Brain
        config.w_match_pool_radius = -1
        testing.expect_value(t, lu.brain_init(&brain, config), lu.Error(lu.API_Error.Invalid_Config))
        config.w_match_pool_radius = 1
        config.w_match_pool_decay = 0
        testing.expect_value(t, lu.brain_init(&brain, config), lu.Error(lu.API_Error.Invalid_Config))
        config.w_match_pool_decay = 1
        config.w_match_pool_min_level = -1
        testing.expect_value(t, lu.brain_init(&brain, config), lu.Error(lu.API_Error.Invalid_Config))
    }

    @(test)
    shape_key__test :: proc(t: ^testing.T) {
        f: Fixture
        fixture__init(t, &f, lu.CONFIGS[.Default], 6, 6, 1)
        defer fixture__terminate(t, &f)

        s_wave: lu.Save_Wave
        testing.expect(t, lu.save_wave_init(&s_wave, &f.brain) == nil)
        defer testing.expect(t, lu.save_wave_terminate(&s_wave) == nil)

        testing.expect(t, lu.push(&s_wave, f.rec, POOL_BLANK[:], 6, 6, 1) == nil)
        testing.expect(t, lu.push(&s_wave, f.rec, POOL_SAVED[:], 6, 6, 1) == nil)
        testing.expect(t, lu.save(&s_wave) == nil)

        // level 1 cells over the two (equal) blocks are twins, the cell over the background is not
        rec_area := lu.s__get_rec_area(&f.brain.s, 0)
        level_1_ix := -1
        for layer, li in rec_area.layers {
            if n, ok := layer.(^lu.S_Layer_N); ok && n.level == 1 do level_1_ix = li
        }
        testing.expect(t, level_1_ix > 0)

        key_at :: proc(s_wave: ^lu.Save_Wave, rec_area: ^lu.S_Area, layer_ix, x, y: int) -> u64 {
            w_cell := lu.s__get_w_cell_from_save_w_table(&s_wave.brain.s, s_wave.wave_ix, rec_area.area_ix, layer_ix, x, y)
            return lu.w_cell__n_cell(w_cell).shape_key
        }
        testing.expect_value(t, key_at(&s_wave, rec_area, level_1_ix, 0, 0), key_at(&s_wave, rec_area, level_1_ix, 4, 4))
        testing.expect(t, key_at(&s_wave, rec_area, level_1_ix, 0, 0) != key_at(&s_wave, rec_area, level_1_ix, 2, 2))
    }
