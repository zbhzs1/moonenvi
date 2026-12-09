///|
test "window bands have the same BSQ output for every source layout" {
  let raster = Raster::open(
    sample_header(samples=3, code=1, offset=2L),
    b"AB\x01\x02\x03\x04\x05\x06\x11\x12\x13\x14\x15\x16",
  )
  let window = { x: 1, y: 0, width: 2, height: 2, }
  for layout in [Bsq, Bil, Bip] {
    let source = raster.convert_layout(layout, LittleEndian)
    assert_true(
      source.read_window(window, bands=[1, 0][:]) ==
      b"\x12\x13\x15\x16\x02\x03\x05\x06",
    )
    assert_true(
      source.read_window(window) == b"\x02\x03\x05\x06\x12\x13\x15\x16",
    )
    let plan = source.header().plan_window(window)
    let calls = []
    let read = plan.read((offset, count) => {
      calls.push((offset, count))
      let start = offset.to_int()
      source.payload()[start:start + count].to_owned()
    })
    assert_true(calls.length() == plan.request_count)
    assert_true(read.length() == plan.output_bytes)
    if layout == Bip {
      assert_true(calls == [(4L, 4), (10L, 4)])
    }
  }
}

///|
test "window plans reject duplicates, overflows, and read budgets before I/O" {
  let header = parse_header(sample_header())
  let w = header.whole_window()
  guard error_of(() => header.plan_window(w, bands=[1, 1][:]))
    is Some(InvalidField("bands", _)) else {
    fail("expected duplicate-band error")
  }
  guard error_of(() => header.plan_window({ ..w, x: 2147483647, }))
    is Some(OutOfBounds) else {
    fail("expected checked bounds")
  }
  guard error_of(() => {
      header.plan_window(w, limits={ max_bytes: 7, max_requests: 10, })
    })
    is Some(InvalidField("window", _)) else {
    fail("expected byte limit error")
  }
  guard error_of(() => {
      header.plan_window(w, limits={ max_bytes: 20, max_requests: 3, })
    })
    is Some(InvalidField("window", _)) else {
    fail("expected request limit error")
  }
  let plan = header.plan_window(w)
  let short = plan.read((_, _) => b"x") catch {
    PayloadLength(2L, 1L) => b"caught"
    error => raise error
  }
  assert_true(short == b"caught")
}
