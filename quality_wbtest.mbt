///|
test "quality uses exact NoData, keeps source coordinates, and reports finite values" {
  let h = parse_header(
    sample_header(
      samples=3,
      bands=1,
      code=5,
      metadata="data ignore value = -999\nband names = {Red}\nwavelength = {650}\nwavelength units = Nanometers\nbbl = {0}\n",
    ),
  )
  let samples : Array[Sample] = [
    F64(0x7ff8000000000123UL),
    F64(0x7ff0000000000000UL),
    F64((-999.0).reinterpret_as_uint64()),
    F64(2.0.reinterpret_as_uint64()),
    F64(4.0.reinterpret_as_uint64()),
    F64(6.0.reinterpret_as_uint64()),
  ]
  let image = h.encode_samples((x, y, _) => samples[y * 3 + x])
  let stat = image.inspect_band(h.whole_window(), 0)
  assert_true(stat.visited == 6L && stat.valid == 3L)
  assert_true(stat.no_data == 1L && stat.nan == 1L && stat.infinite == 1L)
  assert_true(
    stat.wavelength == Some(650.0) && stat.label == Some("Red") && stat.bad_band,
  )
  guard stat.maximum is Some(high) else { fail("missing maximum") }
  assert_true(high.value == 6.0 && high.position.x == 2 && high.position.y == 1)
  assert_true((stat.mean.unwrap_or(-1.0) - 4.0).abs() < 1.0e-14)
  assert_true(
    (stat.stddev.unwrap_or(-1.0) - (8.0 / 3.0).sqrt()).abs() < 1.0e-14,
  )
}

///|
test "quality can read gaps between BIP samples within a fixed budget" {
  let h = parse_header(sample_header(samples=3, lines=2, bands=2, code=2))
  let image = h
    .encode_samples((x, y, band) => I16(100 * band + 3 * y + x))
    .convert_layout(Bip, BigEndian)
  let options = {
    ..QualityOptions::default(),
    max_chunk_bytes: 6,
    max_reads: 4,
  }
  let calls = []
  let stat = image
    .header()
    .inspect_band(
      h.whole_window(),
      1,
      (offset, length) => {
        calls.push(length)
        let index = offset.to_int()
        image.payload()[index:index + length].to_owned()
      },
      options~,
    )
  assert_true(calls == [6, 2, 6, 2])
  assert_true(stat.valid == 6L)
  assert_true((stat.mean.unwrap_or(0.0) - 102.5).abs() < 1.0e-12)
}

///|
test "quality normalizes opposite floating extremes before accumulating variance" {
  let h = parse_header(sample_header(samples=2, lines=1, bands=1, code=5))
  let image = h.encode_samples((x, _, _) => {
    let n = if x == 0 { -1.7e308 } else { 1.7e308 }
    F64(n.reinterpret_as_uint64())
  })
  let stat = image.inspect_band(h.whole_window(), 0)
  assert_true(stat.mean == Some(0.0) && stat.stddev == Some(1.7e308))
}
