/*
    2026 (c) Zaya, https://github.com/zm69

    "Perfect" digits: a separate contour path next to the brain.

    The hand-drawn ideal digits of samples/ideal_digits (1-3 styles per class). The contour of an input digit (its unblurred, deskewed pixels)
    is compared with the contour of every ideal digit by the symmetric chamfer distance:

        chamfer(a, b) = mean over a's edge pixels of the distance to the nearest edge pixel of b
                      + mean over b's edge pixels of the distance to the nearest edge pixel of a

    so an outline that is off by a pixel costs a little instead of not overlapping at all, and both
    a missing and an extra stroke cost. The input is also tried at every shift within +-proto_shift.
    D_c = the smallest distance to an ideal digit of class c (hybrid.odin fuses it with the brain).
*/
package semeion_eval

// Core
    import "core:fmt"
    import "core:math"

// Lu
    import lu "../../src"
    import ideal "../ideal_digits"

///////////////////////////////////////////////////////////////////////////////
// Contours

    Edge_Map :: [DIGIT__PIXEL_COUNT]bool
    Distance_Map :: [DIGIT__PIXEL_COUNT]f32

    PROTO__FAR :: 32 // distance used when a shape has no edges

    Contour :: struct {
        edges: Edge_Map,
        dt: Distance_Map,   // distance of every pixel to the nearest edge pixel
        count: int,         // edge pixels
    }

    // Edge pixel: ink (>= threshold) with a background 4-neighbour; outside the image is background.
    contour__make :: proc(p: ^Pixels, threshold: f64) -> (c: Contour) {
        ink :: proc(p: ^Pixels, x, y: int, threshold: f64) -> bool {
            if x < 0 || y < 0 || x >= DIGIT__W || y >= DIGIT__H do return false
            return p[y * DIGIT__W + x] >= threshold
        }

        xs: [DIGIT__PIXEL_COUNT]int
        ys: [DIGIT__PIXEL_COUNT]int
        for y in 0..<DIGIT__H {
            for x in 0..<DIGIT__W {
                if !ink(p, x, y, threshold) do continue
                if ink(p, x - 1, y, threshold) && ink(p, x + 1, y, threshold) && ink(p, x, y - 1, threshold) && ink(p, x, y + 1, threshold) do continue
                c.edges[y * DIGIT__W + x] = true
                xs[c.count], ys[c.count] = x, y
                c.count += 1
            }
        }

        for y in 0..<DIGIT__H {
            for x in 0..<DIGIT__W {
                best := f32(PROTO__FAR * PROTO__FAR)
                for k in 0..<c.count {
                    dx, dy := f32(xs[k] - x), f32(ys[k] - y)
                    best = min(best, dx * dx + dy * dy)
                }
                c.dt[y * DIGIT__W + x] = math.sqrt(best)
            }
        }
        return
    }

    // Symmetric chamfer distance (lower is closer).
    contour__chamfer :: proc(a, b: ^Contour) -> f64 {
        if a.count == 0 || b.count == 0 do return 2 * PROTO__FAR
        ab, ba: f64
        for i in 0..<DIGIT__PIXEL_COUNT {
            if a.edges[i] do ab += f64(b.dt[i])
            if b.edges[i] do ba += f64(a.dt[i])
        }
        return ab / f64(a.count) + ba / f64(b.count)
    }

///////////////////////////////////////////////////////////////////////////////
// Prototypes

    Prototype :: struct {
        class: int,
        pixels: Pixels,
        contour: Contour,
        features: []lu.Value,   // brain input for -proto-train, see main
    }

    PROTOTYPES: []Prototype

    prototypes__load :: proc(threshold: f64) -> []Prototype {
        protos := make([]Prototype, len(ideal.DRAWINGS))
        for &drawing, k in ideal.DRAWINGS {
            p := &protos[k]
            p.class = drawing.class
            ideal.drawing__pixels(&drawing, p.pixels[:])
            p.contour = contour__make(&p.pixels, threshold)
        }
        return protos
    }

    prototypes__destroy :: proc(protos: []Prototype) {
        for p in protos do delete(p.features)
        delete(protos)
    }

    // D_c: smallest chamfer distance of the digit (at any shift within +-shift) to a prototype of class c.
    prototype__class_distances :: proc(raw: ^Pixels, shift: int, threshold: f64) -> (dists: [DIGIT__VALUE_COUNT]f64) {
        for &d in dists do d = max(f64)

        shifted: Pixels
        for dy in -shift..=shift {
            for dx in -shift..=shift {
                features__shift(raw[:], shifted[:], dx, dy)
                c := contour__make(&shifted, threshold)
                for &p in PROTOTYPES do dists[p.class] = min(dists[p.class], contour__chamfer(&c, &p.contour))
            }
        }
        return
    }

    // Prints every prototype and the first digit with its contour (o = edge, # = inner ink).
    prototypes__show :: proc(digits: []Digit, threshold: f64) {
        print :: proc(title: string, p: ^Pixels, threshold: f64) {
            c := contour__make(p, threshold)
            fmt.println(title)
            for y in 0..<DIGIT__H {
                for x in 0..<DIGIT__W {
                    i := y * DIGIT__W + x
                    fmt.print(c.edges[i] ? "o" : p[i] >= threshold ? "#" : ".")
                }
                fmt.println()
            }
        }

        for &p, k in PROTOTYPES do print(fmt.tprintf("prototype %v: class %v", k, p.class), &p.pixels, threshold)
        if len(digits) > 0 {
            d := &digits[0]
            dists := prototype__class_distances(&d.raw, 2, threshold)
            print(fmt.tprintf("digit 0: class %v, class distances %.2f", d.name, dists), &d.raw, threshold)
        }
    }
