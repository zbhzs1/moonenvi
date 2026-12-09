///|
test "crop transfer matches in-memory export with bounded multi-column tiles" {
  let source = Raster::open(
    sample_header(samples=4, lines=3, bands=3, offset=5L, code=2),
    Bytes::from_array(Array::makei(77, i => (i * 7).to_byte())),
  )
  let window = { x: 1, y: 1, width: 3, height: 2, }
  for layout in [Bsq, Bil, Bip] {
    let input = source.convert_layout(layout, BigEndian)
    let header = input.header()
    for bands in [[2, 0], [0, 1, 2]] {
      let expected = header.plan_window(window, bands=bands[:]).output_header()
      let plan = header.plan_crop_transfer(
        window,
        bands=bands[:],
        max_tile_bytes=7,
      )
      let actual = FixedArray::make(expected.file_size().to_int(), b'\x00')
      let mut calls = 0L
      plan.execute(
        (offset, count) => {
          assert_true(count <= 7)
          calls += 1L
          let i = offset.to_int()
          input.payload()[i:i + count].to_owned()
        },
        (offset, bytes) => {
          for i in 0..<bytes.length() {
            actual[offset.to_int() + i] = bytes[i]
          }
        },
      )
      assert_true(calls == plan.read_requests)
      assert_true(plan.output.encode() == expected.encode())
      assert_true(
        Bytes::from_array(actual[:]) ==
        input.read_window(window, bands=bands[:]),
      )
      guard error_of(() => {
          ignore(
            header.plan_crop_transfer(
              window,
              bands=bands[:],
              max_tile_bytes=7,
              max_read_requests=calls - 1L,
            ),
          )
        })
        is Some(InvalidField("crop", _)) else {
        fail("request cap must reject before transfer")
      }
    }
  }
}
