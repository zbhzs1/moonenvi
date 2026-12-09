///|
fn compare_reader(raster : Raster, position : Int64, length : Int32) -> Bytes {
  let start = position.to_int()
  raster.payload()[start:start + length].to_owned()
}

///|
test "compare normalizes complex endianness, reports metadata and sample differences" {
  let h = parse_header(
    sample_header(
      samples=2,
      lines=1,
      bands=2,
      code=6,
      offset=1L,
      metadata="sensor type = Test\n",
    ),
  )
  let a = h.encode_samples((_, _, _) => C32(0x3F800000U, 0xC0000000U))
  let b = a.convert_layout(Bip, BigEndian)
  let equal = compare_rasters(
    a.header(),
    b.header(),
    (i, n) => compare_reader(a, i, n),
    (i, n) => compare_reader(b, i, n),
  )
  assert_true(equal.equal() && equal.compared_samples == 4L)
  let revised = { ..b.header(), metadata: [("sensor type", "Changed")], }
  let c = revised.encode_samples((x, _, band) => {
    if x == 1 && band == 0 {
      C32(0x3F800000U, 0x40000000U)
    } else {
      C32(0x3F800000U, 0xC0000000U)
    }
  })
  let mismatch = compare_rasters(
    a.header(),
    c.header(),
    (i, n) => compare_reader(a, i, n),
    (i, n) => compare_reader(c, i, n),
  )
  assert_true(!mismatch.equal() && mismatch.different_samples == 1L)
  assert_true(mismatch.examples[0].x == 1 && mismatch.examples[0].band == 0)
  assert_true(mismatch.examples[0].left == "3f800000c0000000")
  assert_true(mismatch.header_problems[0].field == Some("sensor type"))
}
