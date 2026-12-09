///|
test "spectral catalog selects unit-normalized bands and honors BBL" {
  let h = parse_header(
    sample_header(
      bands=3,
      metadata="wavelength = {0.45, 0.5, 0.7}\nwavelength units = Micrometers\nbbl = {1, 0, 1}\n",
    ),
  )
  let bands = h.band_catalog()
  assert_true(bands.between(450.0, 500.0, Nanometers) == [0])
  assert_true(
    bands.between(14285.0, 20001.0, Wavenumber, include_bad=true) == [1, 2],
  )
  guard bands.nearest(500.0, Nanometers) is Some(next) else {
    fail("expected an available band")
  }
  assert_true(next.index == 0)
  guard bands.nearest(500.0, Nanometers, include_bad=true) is Some(exact) else {
    fail("expected bad band with explicit request")
  }
  assert_true(exact.index == 1)
}

///|
test "spectrum table preserves raw bits and exports calibrated value separately" {
  let text = sample_header(
    samples=1,
    lines=1,
    bands=2,
    code=2,
    metadata="band names = {Red \"B1\", Blue}\ndata ignore value = -999\ndata gain values = {0.5, 2}\ndata offset values = {1, 2}\n",
  )
  let h = parse_header(text)
  let r = h.encode_samples((_, _, band) => {
    I16(if band == 0 { 20 } else { -999 })
  })
  let table = h.spectrum_table(
    0,
    0,
    (offset, count) => {
      let start = offset.to_int()
      r.payload()[start:start + count].to_owned()
    },
    options={ ..SpectrumOptions::default(), apply_gain_offset: true, },
  )
  assert_true(table.rows[0].calibrated == Some(11.0))
  assert_true(table.rows[0].original_bits == "1400")
  assert_true(table.rows[1].no_data && table.rows[1].calibrated is None)
  assert_true(table.csv().contains("\"Red \"\"B1\"\"\""))
}
