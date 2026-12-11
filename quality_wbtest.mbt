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

///|
test "wide NoData matching and extrema distinguish neighbors beyond binary64 precision" {
  let header = parse_header(
    sample_header(
      samples=3,
      lines=1,
      bands=1,
      code=15,
      metadata="data ignore value = 18446744073709551615\n",
    ),
  )
  let values : Array[Sample] = [
    U64(18446744073709551614UL),
    U64(18446744073709551613UL),
    U64(18446744073709551615UL),
  ]
  let raster = header.encode_samples((x, _, _) => values[x])
  header.validate_metadata()
  let stats = raster.inspect_band(header.whole_window(), 0)
  assert_true(
    stats.valid == 2L && stats.no_data == 1L && stats.stddev == Some(0.5),
  )
  guard stats.minimum is Some(low) && stats.maximum is Some(high) else {
    fail("expected extrema")
  }
  assert_true(
    low.position.x == 1 && low.integer64 == Some("18446744073709551613"),
  )
  assert_true(
    high.position.x == 0 && high.integer64 == Some("18446744073709551614"),
  )
}

///|
test "strict validation rejects overflowing and nonintegral wide NoData markers" {
  for
    (code, marker) in [
      (14, "-9223372036854775809"),
      (14, "9223372036854775808"),
      (15, "18446744073709551616"),
      (15, "-1"),
      (15, "1.5"),
    ] {
    let h = parse_header(
      sample_header(code~, metadata="data ignore value = \{marker}\n"),
    )
    guard error_of(() => h.validate_metadata())
      is Some(InvalidField("data ignore value", _)) else {
      fail("invalid NoData marker accepted: \{marker}")
    }
  }
}

///|
test "signed integer mean preserves the residual after extrema cancel" {
  let h = parse_header(sample_header(samples=2, lines=1, bands=1, code=14))
  let values : Array[Sample] = [
    I64(-9223372036854775808L),
    I64(9223372036854775807L),
  ]
  for reversed in [false, true] {
    let r = h.encode_samples((x, _, _) => {
      values[if reversed { 1 - x } else { x }]
    })
    assert_true(r.inspect_band(h.whole_window(), 0).mean == Some(-0.5))
  }
}
