///|
test "map grid projects source sample coordinates and clips overlap explicitly" {
  let header = parse_header(
    sample_header(
      samples=6,
      lines=4,
      metadata="map info = {UTM, 2, 3, 500000, 4000000, 30, 20, 12, North, WGS-84}\n",
    ),
  )
  let grid = header.map_grid()
  let point = grid.project({ x: 2.5, y: 1.5, })
  assert_true(point.east == 500045.0 && point.north == 4000010.0)
  let inverse = grid.unproject(point)
  assert_true(inverse.x == 2.5 && inverse.y == 1.5)
  assert_true(grid.window(grid.sample_bounds()) == header.whole_window())
  let bounds = {
    west: 499900.0,
    south: 3999999.0,
    east: 500050.0,
    north: 4000031.0,
  }
  assert_true(
    grid.window(bounds, clip=true) == { x: 0, y: 1, width: 3, height: 2, },
  )
  guard error_of(() => ignore(grid.window(bounds))) is Some(OutOfBounds) else {
    fail("strict extent")
  }
  let empty = { ..bounds, east: 499950.0, }
  guard error_of(() => ignore(grid.window(empty, clip=true)))
    is Some(OutOfBounds) else {
    fail("disjoint extent")
  }
}
