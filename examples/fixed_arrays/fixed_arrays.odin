package fixed_arrays

// Nested fixed arrays, struct-with-array, checked
// indexing and compound indexed assignment.
// Invariant: totals[r] == sum(cells[r]).

Grid :: struct {
    cells:  [2][3]i16,
    totals: [2]i32,
}

@(raven_checked)
grid_get :: proc(g: Grid, r, c: u32) -> i16 {
    return g.cells[r][c]
}

@(raven_checked)
grid_add_cell :: proc(g: ^Grid, r, c: u32, d: i16) {
    g.cells[r][c] += d
    g.totals[r] += i32(d)
}

@(raven_checked)
grid_zero :: proc(g: ^Grid) {
    g^ = Grid{}
}
