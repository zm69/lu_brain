/*
    2026 (c) Zaya, https://github.com/zm69
*/
package lu_brain

// Base
    import "base:runtime"

// Core
    import "core:fmt"
    import "core:math"

///////////////////////////////////////////////////////////////////////////////
// W_Queue -- double-buffered work list: items added while processing `curr` go to `next`.

    W_Queue :: struct($T: typeid) {
        curr: [dynamic]T,
        next: [dynamic]T,
    }

    w_queue__init :: proc(self: ^W_Queue($T), cap: int, allocator: runtime.Allocator) -> runtime.Allocator_Error {
        self.curr = make([dynamic]T, 0, cap, allocator) or_return
        self.next = make([dynamic]T, 0, cap, allocator) or_return
        return nil
    }

    w_queue__terminate :: proc(self: ^W_Queue($T)) -> runtime.Allocator_Error {
        delete(self.next) or_return
        delete(self.curr) or_return
        self.next = nil
        self.curr = nil
        return nil
    }

    w_queue__has_next :: #force_inline proc "contextless" (self: ^W_Queue($T)) -> bool {
        return len(self.next) > 0
    }

    // Moves `next` into `curr` for processing.
    w_queue__swap :: proc(self: ^W_Queue($T)) {
        when VALIDATIONS do assert(len(self.curr) == 0)
        self.curr, self.next = self.next, self.curr
    }

    w_queue__clear :: proc(self: ^W_Queue($T)) {
        clear(&self.curr)
        clear(&self.next)
    }

///////////////////////////////////////////////////////////////////////////////
// W_Processor_Stats

    W_Processor_Stats :: struct {
        cells_processed: int,
    }

///////////////////////////////////////////////////////////////////////////////
// W_Match_Processor -- fires signals up from VP cells through n_cells to labels.

    // Float tolerance for sig invariants (sig >= default_sig * breakpoint was checked in multiplied form).
    W_MATCH__SIG_EPSILON :: 1e-9

    W_Match_Item :: struct {
        match_ix: W_Match_Ix,
        s_column: ^S_Column,
        cell_ix: u32,
    }

    W_Match_Processor :: struct {
        block_id: Block_Id,
        wave_ix: int,

        s: ^S,
        match_cell_mem: ^W_Match_Cell_Mem,
        la_column: ^La_Column,

        queue: W_Queue(W_Match_Item),

        results: [dynamic]Label,     // sorted, best first, at most results_size
        results_hidden: [dynamic]int, // per result: labels that tied with it (see add_result)
        results_total: int,
        results_size: int,
        sig_breakpoint: Value,
        label_scoring: Label_Scoring,
        max_level: int,
        idf_power: Value,
        purity_power: Value,
        contour_boost: Value,
        pool_radius: int,
        pool_min_level: int,
        pool_decay: Value,
        labels_used: int,   // labels with cells, for idf, counted at the start of every run

        stats: W_Processor_Stats,
    }

    w_match_processor__init :: proc(
        self: ^W_Match_Processor,
        s: ^S,
        config: ^Config,
        match_cell_mem: ^W_Match_Cell_Mem,
        la_column: ^La_Column,
        allocator: runtime.Allocator,
    ) -> runtime.Allocator_Error {
        self.block_id = BLOCK_ID__NOT_SET
        self.wave_ix = NOT_SET
        self.s = s
        self.match_cell_mem = match_cell_mem
        self.la_column = la_column
        self.results_size = config.w_match_results_size
        self.sig_breakpoint = config.w_match_sig_breakpoint
        self.label_scoring = config.w_match_label_scoring
        self.max_level = config.w_match_max_level
        self.idf_power = config.w_match_idf_power
        self.purity_power = config.w_match_purity_power
        self.contour_boost = config.w_match_contour_boost
        self.pool_radius = config.w_match_pool_radius
        self.pool_min_level = config.w_match_pool_min_level
        self.pool_decay = config.w_match_pool_decay

        w_queue__init(&self.queue, config.w_match_processor_queue_size, allocator) or_return
        self.results = make([dynamic]Label, 0, self.results_size, allocator) or_return
        self.results_hidden = make([dynamic]int, 0, self.results_size, allocator) or_return

        return nil
    }

    w_match_processor__terminate :: proc(self: ^W_Match_Processor) -> runtime.Allocator_Error {
        delete(self.results_hidden) or_return
        delete(self.results) or_return
        self.results_hidden = nil
        self.results = nil
        return w_queue__terminate(&self.queue)
    }

    // slot: the child slot the sig arrives through, or -1 (VP children). With position pooling a
    // slot can be reached by a child and its twins, so only the best sig per slot counts.
    w_match_processor__fire_n_cell :: proc(self: ^W_Match_Processor, s_column: ^S_Column, cell_ix: u32, sig: Value, slot := -1) -> Error {
        n_cell := &s_column.cells[cell_ix]

        match_ix := n_cell__get_and_reset_match_cell(n_cell, self.block_id, self.wave_ix, self.match_cell_mem) or_return
        match_cell := w_match_cell_mem__get(self.match_cell_mem, match_ix)

        if self.pool_radius > 0 && slot >= 0 {
            slot_sig := &match_cell.slot_sig[W_Child_Pos(slot)]
            if sig <= slot_sig^ do return nil
            match_cell.sig += sig - slot_sig^
            slot_sig^ = sig
        } else {
            match_cell.sig += sig
        }

        if w_match_cell__is_sig_over_breakpoint(match_cell, n_cell, self.sig_breakpoint) {
            match_cell.fired = true

            append(&self.queue.next, W_Match_Item{ match_ix = match_ix, s_column = s_column, cell_ix = cell_ix }) or_return

            self.stats.cells_processed += 1
        }

        return nil
    }

    w_match_processor__fire_n_parents :: proc(self: ^W_Match_Processor, link_mem: ^N_Link_Mem, sig: Value, head: N_Link_Ix, slot := -1) -> Error {
        for link := n_link_mem__get(link_mem, head); link != nil; link = n_link_mem__get(link_mem, link.next) {
            located, ok := s__find_n_cell(self.s, link.n_addr).(N_Located_N)
            when VALIDATIONS do assert(ok)

            w_match_processor__fire_n_cell(self, located.s_column, u32(link.n_addr.cell_ix), sig, slot) or_return
        }
        return nil
    }

    w_match_processor__fire_vp_parents_with_sig :: proc(self: ^W_Match_Processor, n_cell_vp: ^N_Cell_VP, s_column_comp: ^S_Column_Comp, sig: Value) -> Error {
        when VALIDATIONS do assert(sig > 0)

        if n_cell_vp.parents == N_LINK_IX__NULL do return nil
        return w_match_processor__fire_n_parents(self, &s_column_comp.link_mem, sig, n_cell_vp.parents)
    }

    w_match_processor__fire_n_parents_with_sig :: proc(self: ^W_Match_Processor, n_cell: ^N_Cell, s_column: ^S_Column, sig: Value) -> Error {
        when VALIDATIONS do assert(sig > 0)

        for head, pos in n_cell.parents {
            if head == N_LINK_IX__NULL do continue
            w_match_processor__fire_n_parents(self, &s_column.link_mem, sig, head, int(pos)) or_return
        }
        return nil
    }

    // Position pooling: fires the parents of the cell's twins (same shape_key) in the columns within
    // pool_radius (Chebyshev distance d) of its own, with sig * pool_decay^d. Parents count one sig
    // per child slot, so a twin never adds to a slot its own child already filled.
    w_match_processor__fire_twins :: proc(self: ^W_Match_Processor, n_cell: ^N_Cell, s_column: ^S_Column, sig: Value) -> Error {
        s_table := s_column.s_table
        r := self.pool_radius
        key := n_cell.shape_key

        for dy in -r..=r {
            ny := s_column.y + dy
            if ny < 0 || ny >= s_table.h do continue

            for dx in -r..=r {
                nx := s_column.x + dx
                if (dx == 0 && dy == 0) || nx < 0 || nx >= s_table.w do continue

                twin_column := s_table__get_column(s_table, nx, ny)
                twin_ix := s_column__find_twin(twin_column, key)
                if twin_ix < 0 do continue

                d := max(abs(dx), abs(dy))
                twin_sig := sig * math.pow(self.pool_decay, Value(d))
                if twin_sig <= 0 do continue

                w_match_processor__fire_n_parents_with_sig(self, &twin_column.cells[twin_ix], twin_column, twin_sig) or_return
            }
        }
        return nil
    }

    w_match_processor__fire_n_labels_with_sig :: proc(self: ^W_Match_Processor, n_cell: ^N_Cell, s_column: ^S_Column, sig: Value) {
        when VALIDATIONS do assert(sig > 0)

        link_mem := &self.la_column.la_link_mem

        weighted_sig := sig * w_match_processor__pattern_weight(self, n_cell, s_column)

        for link := la_link_mem__get(link_mem, n_cell.labels); link != nil; link = la_link_mem__get(link_mem, link.next) {
            la_cell := la_column__get_la_cell(self.la_column, link.la_ix)
            when VALIDATIONS do assert(la_cell != nil)

            match_cell := la_cell__get_and_reset_match_cell(la_cell, self.block_id, self.wave_ix)
            w_la_match_cell__add_sig(match_cell, n_cell.addr, weighted_sig * link.weight)
        }
    }

    // Weight of a fired cell's signal to its labels: 1 unless idf / purity / contour weighting is enabled.
    w_match_processor__pattern_weight :: proc(self: ^W_Match_Processor, n_cell: ^N_Cell, s_column: ^S_Column) -> (weight: Value) {
        weight = 1
        if self.idf_power == 0 && self.purity_power == 0 && self.contour_boost == 0 do return

        if self.contour_boost > 0 do weight *= 1 + self.contour_boost * w_match_processor__contrast(self, n_cell, s_column)
        if self.idf_power == 0 && self.purity_power == 0 do return

        link_mem := &self.la_column.la_link_mem

        labels := int(n_cell.labels_count)
        if labels == 0 do return

        groups: [LA_GROUPS__MAX]int
        if self.purity_power > 0 {
            for link := la_link_mem__get(link_mem, n_cell.labels); link != nil; link = la_link_mem__get(link_mem, link.next) {
                group := self.la_column.cells[link.la_ix].group
                if group >= 0 && group < LA_GROUPS__MAX do groups[group] += 1
            }
        }

        if self.idf_power > 0 {
            idf := math.ln(Value(self.labels_used + 1) / Value(labels))
            weight *= math.pow(max(idf, 0), self.idf_power)
        }

        if self.purity_power > 0 {
            majority := 0
            for n in groups do majority = max(majority, n)
            if majority > 0 do weight *= math.pow(Value(majority) / Value(labels), self.purity_power)
        }

        return
    }

    // Contour content of a cell's pattern: the largest value-step range among the VP cells under it
    // (searched at most W_MATCH__CONTRAST_DEPTH layers down, so rec level 1 and the rec base),
    // per component, 0 (uniform) .. 1 (min to max step). 0 for higher cells.
    W_MATCH__CONTRAST_DEPTH :: 2

    W_Contrast_Acc :: struct {
        comps: int,
        layers: [REC__COMP_CONFIGS_MAX]int,
        lo: [REC__COMP_CONFIGS_MAX]int,
        hi: [REC__COMP_CONFIGS_MAX]int,
        steps: [REC__COMP_CONFIGS_MAX]int,
        too_deep: bool,
    }

    w_match_processor__contrast :: proc(self: ^W_Match_Processor, n_cell: ^N_Cell, s_column: ^S_Column) -> (contrast: Value) {
        acc: W_Contrast_Acc
        w_match_processor__contrast_collect(self, n_cell, s_column, W_MATCH__CONTRAST_DEPTH, &acc)
        if acc.too_deep do return 0

        for k in 0..<acc.comps {
            if acc.steps[k] > 1 do contrast = max(contrast, Value(acc.hi[k] - acc.lo[k]) / Value(acc.steps[k] - 1))
        }
        return
    }

    @(private="file")
    w_match_processor__contrast_collect :: proc(self: ^W_Match_Processor, n_cell: ^N_Cell, s_column: ^S_Column, depth: int, acc: ^W_Contrast_Acc) {
        link_mem := &s_column.link_mem
        for link := n_link_mem__get(link_mem, n_cell.children); link != nil; link = n_link_mem__get(link_mem, link.next) {
            if acc.too_deep do return

            switch located in s__find_n_cell(self.s, link.n_addr) {
                case N_Located_N:
                    if depth <= 1 {
                        acc.too_deep = true
                        return
                    }
                    w_match_processor__contrast_collect(self, located.n_cell, located.s_column, depth - 1, acc)

                case N_Located_VP:
                    layer := int(link.n_addr.layer_ix)
                    z := located.n_cell_vp.z

                    k := 0
                    for k < acc.comps && acc.layers[k] != layer do k += 1
                    if k == acc.comps {
                        if acc.comps == REC__COMP_CONFIGS_MAX do continue
                        acc.layers[k], acc.lo[k], acc.hi[k], acc.steps[k] = layer, z, z, len(located.s_column_comp.cells)
                        acc.comps += 1
                    } else {
                        acc.lo[k], acc.hi[k] = min(acc.lo[k], z), max(acc.hi[k], z)
                    }
            }
        }
    }

    w_match_processor__run_iteration :: proc(self: ^W_Match_Processor) -> (cells_processed: int, err: Error) {
        w_queue__swap(&self.queue)

        for item in self.queue.curr {
            n_cell := &item.s_column.cells[item.cell_ix]
            match_cell := w_match_cell_mem__get(self.match_cell_mem, item.match_ix)

            fire_sig := match_cell.sig / n_cell.default_sig

            when VALIDATIONS {
                assert(fire_sig >= self.sig_breakpoint - W_MATCH__SIG_EPSILON)
                assert(fire_sig <= 1.0 + W_MATCH__SIG_EPSILON)
            }

            level := s__get_level(self.s, n_cell.addr)
            if self.max_level == 0 || level < self.max_level {
                w_match_processor__fire_n_parents_with_sig(self, n_cell, item.s_column, fire_sig) or_return

                if self.pool_radius > 0 && level >= self.pool_min_level {
                    w_match_processor__fire_twins(self, n_cell, item.s_column, fire_sig) or_return
                }
            }

            if n_cell.labels != LA_LINK_IX__NULL {
                when DEEP_DEBUG do fmt.printf("\nN_CELL has label (cell_ix=%v) link=%v", n_cell.addr.cell_ix, n_cell.labels)
                w_match_processor__fire_n_labels_with_sig(self, n_cell, item.s_column, fire_sig)
            }

            cells_processed += 1
        }

        clear(&self.queue.curr)

        return
    }

    // Inserts label into the sorted results (best first), keeping at most results_size labels.
    // Equal labels are ranked after existing ones.
    @(private="file")
    w_match_processor__add_result_sorted :: proc(self: ^W_Match_Processor, label: Label) -> runtime.Allocator_Error {
        if len(self.results) >= self.results_size {
            if label__compare(self.results[len(self.results) - 1], label) <= 0 do return nil
            pop(&self.results)
            pop(&self.results_hidden)
            self.results_total -= 1
        }

        ix := len(self.results)
        for r, i in self.results {
            if label__compare(label, r) < 0 {
                ix = i
                break
            }
        }

        inject_at(&self.results, ix, label) or_return
        inject_at(&self.results_hidden, ix, 0) or_return
        self.results_total += 1

        return nil
    }

    // Inserts label into the sorted results (best first), replicating the C sorted skip list:
    //   - a label that compares equal (0) to an existing result is counted but hidden behind it,
    //   - hidden labels count toward results_size and are dropped before visible ones.
    // Used for Label_Scoring.Max (C behavior).
    @(private="file")
    w_match_processor__add_result :: proc(self: ^W_Match_Processor, label: Label) -> runtime.Allocator_Error {
        if self.label_scoring != .Max do return w_match_processor__add_result_sorted(self, label)

        if self.results_total >= self.results_size {
            last := len(self.results) - 1
            if label__compare(self.results[last], label) <= 0 do return nil

            if self.results_hidden[last] > 0 {
                self.results_hidden[last] -= 1
            } else {
                pop(&self.results)
                pop(&self.results_hidden)
            }
            self.results_total -= 1
        }

        ix := len(self.results)
        for r, i in self.results {
            cmp := label__compare(label, r)

            if cmp == 0 {
                self.results_hidden[i] += 1
                self.results_total += 1
                return nil
            }

            if cmp < 0 {
                ix = i
                break
            }
        }

        inject_at(&self.results, ix, label) or_return
        inject_at(&self.results_hidden, ix, 0) or_return
        self.results_total += 1

        return nil
    }

    w_match_processor__prepare_results :: proc(self: ^W_Match_Processor) -> Error {
        for &la_cell in self.la_column.cells {
            if la_cell.children_count == 0 do continue

            match_cell := &la_cell.w_match_cells[self.wave_ix]

            if w_la_match_cell__no_sig(match_cell) do continue
            if match_cell.block_id != self.block_id do continue

            w_match_processor__add_result(self, Label{
                id = la_cell.la_ix,
                sig = w_la_match_cell__score(match_cell, self.label_scoring),
                sig_received_count = match_cell.sig_received_count,
            }) or_return
        }

        return nil
    }

    w_match_processor__run :: proc(self: ^W_Match_Processor) -> Error {
        if self.idf_power > 0 {
            self.labels_used = 0
            for &la_cell in self.la_column.cells do if la_cell.children_count > 0 do self.labels_used += 1
        }

        for w_queue__has_next(&self.queue) {
            when DEEP_DEBUG {
                fmt.printf("\nMATCH PROCESSOR BATCH:")
                w_match_processor__print_symbols(self)
            }

            w_match_processor__run_iteration(self) or_return
        }

        return w_match_processor__prepare_results(self)
    }

    w_match_processor__reset_results :: proc(self: ^W_Match_Processor) {
        clear(&self.results)
        clear(&self.results_hidden)
        self.results_total = 0
        self.stats = {}
    }

    w_match_processor__print_symbols :: proc(self: ^W_Match_Processor) {
        for item in self.queue.next {
            n_cell := &item.s_column.cells[item.cell_ix]
            match_cell := w_match_cell_mem__get(self.match_cell_mem, item.match_ix)
            fmt.printf("\n[%v, %v] sig=%.f | ", item.s_column.x, item.s_column.y, match_cell.sig)
            n_addr__print(n_cell.addr)
        }
    }

///////////////////////////////////////////////////////////////////////////////
// W_Del_Processor -- removes n_cells top-down: a cell without parents unlinks its children,
// which are then processed in turn.

    W_Del_Item :: struct {
        s_column: ^S_Column,
        cell_ix: u32,
        force: bool,    // delete even if the cell still has labels (explicit delete_neuron)
    }

    W_Del_Processor :: struct {
        s: ^S,
        keep_labeled: bool, // not C: keep cells that are still linked to other labels
        queue: W_Queue(W_Del_Item),
        stats: W_Processor_Stats,
    }

    w_del_processor__init :: proc(self: ^W_Del_Processor, s: ^S, list_size: int, allocator: runtime.Allocator) -> runtime.Allocator_Error {
        self.s = s
        self.keep_labeled = s.config.w_delete_keep_labeled
        return w_queue__init(&self.queue, list_size, allocator)
    }

    w_del_processor__terminate :: proc(self: ^W_Del_Processor) -> runtime.Allocator_Error {
        return w_queue__terminate(&self.queue)
    }

    w_del_processor__add :: proc(self: ^W_Del_Processor, s_column: ^S_Column, cell_ix: u32, force := false) -> runtime.Allocator_Error {
        _, err := append(&self.queue.next, W_Del_Item{ s_column = s_column, cell_ix = cell_ix, force = force })
        return err
    }

    w_del_processor__run_iteration :: proc(self: ^W_Del_Processor) -> (cells_processed: int, err: Error) {
        w_queue__swap(&self.queue)

        for item in self.queue.curr {
            s_column := item.s_column
            n_cell := &s_column.cells[item.cell_ix]

            // Still used by other parents
            if n_cell__has_parents(n_cell) do continue

            // Still used by other labels (not C, see Config.w_delete_keep_labeled)
            if self.keep_labeled && !item.force && n_cell.labels != LA_LINK_IX__NULL do continue

            if n_cell.children != N_LINK_IX__NULL {
                link_mem := &s_column.link_mem
                link_ix := n_cell.children

                for link_ix != N_LINK_IX__NULL {
                    link := n_link_mem__get(link_mem, link_ix)

                    switch located in s__find_n_cell(self.s, link.n_addr) {
                        case N_Located_N:
                            n_cell__remove_links_to_parent(located.n_cell, n_cell.addr, &located.s_column.link_mem) or_return
                            w_del_processor__add(self, located.s_column, u32(located.n_cell.addr.cell_ix)) or_return

                        case N_Located_VP:
                            n_link_mem__remove(&located.s_column_comp.link_mem, &located.n_cell_vp.parents, n_cell.addr) or_return
                    }

                    next := link.next
                    n_link_mem__free(link_mem, link_ix) or_return
                    link_ix = next
                }

                n_cell.children = N_LINK_IX__NULL
                s_column__free_n_cell(s_column, n_cell)
            }

            cells_processed += 1
        }

        clear(&self.queue.curr)

        return
    }

    w_del_processor__run :: proc(self: ^W_Del_Processor) -> Error {
        for w_queue__has_next(&self.queue) {
            w_del_processor__run_iteration(self) or_return
        }
        return nil
    }

///////////////////////////////////////////////////////////////////////////////
// W_Restore_Processor -- walks down from n_cells to VP cells and rebuilds the values.

    W_Restore_Item :: struct {
        s_column: ^S_Column,
        cell_ix: u32,
    }

    W_Restore_Processor :: struct {
        block_id: Block_Id,
        wave_ix: int,

        s: ^S,
        queue: W_Queue(W_Restore_Item),
        stats: W_Processor_Stats,

        data: ^Data, // restored values (points into the comp layer's restore data)
    }

    w_restore_processor__init :: proc(self: ^W_Restore_Processor, wave_id, wave_ix: int, s: ^S, list_size: int, allocator: runtime.Allocator) -> runtime.Allocator_Error {
        self.block_id = Block_Id{ wave_id, 0 }
        self.wave_ix = wave_ix
        self.s = s
        self.data = nil
        return w_queue__init(&self.queue, list_size, allocator)
    }

    w_restore_processor__terminate :: proc(self: ^W_Restore_Processor) -> runtime.Allocator_Error {
        return w_queue__terminate(&self.queue)
    }

    w_restore_processor__reset :: proc(self: ^W_Restore_Processor) {
        block_id__increase_block_ix(&self.block_id)
        w_queue__clear(&self.queue)
        self.stats = {}
        self.data = nil
    }

    w_restore_processor__add :: proc(self: ^W_Restore_Processor, s_column: ^S_Column, cell_ix: u32) -> runtime.Allocator_Error {
        _, err := append(&self.queue.next, W_Restore_Item{ s_column = s_column, cell_ix = cell_ix })
        return err
    }

    w_restore_processor__run_iteration :: proc(self: ^W_Restore_Processor) -> (cells_processed: int, err: Error) {
        w_queue__swap(&self.queue)

        for item in self.queue.curr {
            n_cell := &item.s_column.cells[item.cell_ix]
            link_mem := &item.s_column.link_mem

            for link := n_link_mem__get(link_mem, n_cell.children); link != nil; link = n_link_mem__get(link_mem, link.next) {
                switch located in s__find_n_cell(self.s, link.n_addr) {
                    case N_Located_N:
                        restore_cell := &located.n_cell.w_restore_cells[self.wave_ix]
                        if restore_cell.block_id == self.block_id do continue

                        restore_cell.block_id = self.block_id
                        w_restore_processor__add(self, located.s_column, u32(located.n_cell.addr.cell_ix)) or_return

                    case N_Located_VP:
                        data := &located.s_layer_comp.p_view.w_restore_data[self.wave_ix]
                        if self.data == nil {
                            for &v in data.values do v = 0
                            self.data = data
                        }

                        column_ix := located.s_column_comp.column_ix
                        value := located.n_cell_vp.value

                        if data.values[column_ix] > 0 {
                            data.values[column_ix] = (data.values[column_ix] + value) / 2
                        } else {
                            data.values[column_ix] = value
                        }
                }
            }

            cells_processed += 1
        }

        clear(&self.queue.curr)

        return
    }

    w_restore_processor__run :: proc(self: ^W_Restore_Processor) -> Error {
        for w_queue__has_next(&self.queue) {
            w_restore_processor__run_iteration(self) or_return
        }
        return nil
    }
