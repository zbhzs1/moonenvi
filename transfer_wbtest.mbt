///|
test "streaming transfer matches full-memory output under narrow tiles" {
  let h = sample_header(samples=3, lines=2, bands=2, offset=3L, code=2)
  let data = Bytes::from_array(Array::makei(27, i => (i * 17).to_byte()))
  let raster = Raster::open(h, data)
  for source_layout in [Bsq, Bil, Bip] {
    let source = raster.convert_layout(source_layout, BigEndian)
    for dest_layout in [Bsq, Bil, Bip] {
      for dest_order in [LittleEndian, BigEndian] {
        let expected = source.convert_layout(dest_layout, dest_order).payload()
        for budget in [4, 9, 120] {
          let plan = source
            .header()
            .plan_transfer(dest_layout, dest_order, max_tile_bytes=budget)
          let bytes = FixedArray::make(27, b'\x00')
          let visited = FixedArray::make(27, false)
          plan.execute(
            (offset, length) => {
              assert_true(length <= budget)
              let i = offset.to_int()
              source.payload()[i:i + length].to_owned()
            },
            (offset, part) => {
              assert_true(part.length() <= budget)
              let start = offset.to_int()
              for i in 0..<part.length() {
                assert_true(!visited[start + i])
                visited[start + i] = true
                bytes[start + i] = part[i]
              }
            },
          )
          assert_true(Bytes::from_array(bytes[:]) == expected)
          for value in visited {
            assert_true(value)
          }
        }
      }
    }
  }
}
