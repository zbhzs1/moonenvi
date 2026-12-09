///|
test "resampling sorts wavelengths and rejects bad anchors and wide intervals" {
  let raster = Raster::open(
    sample_header(
      samples=1,
      lines=1,
      bands=4,
      metadata="wavelength = {0.7, 0.4, 0.6, 0.5}\nwavelength units = Micrometers\nbbl = {1, 1, 0, 1}\ndata gain values = {2, 2, 2, 2}\n",
    ),
    b"\x28\x0a\x1e\x14",
  )
  let h = raster.header()
  let table = h.spectrum_table(0, 0, (offset, count) => {
    let i = offset.to_int()
    raster.payload()[i:i + count].to_owned()
  })
  let targets = [390.0, 400.0, 450.0, 550.0, 600.0, 700.0, 710.0]
  let result = table.resample(targets[:], Nanometers, options={
    ..ResampleOptions::default(),
    mode: GainOffset,
  })
  let rows = result.rows
  assert_true(rows[0].status == OutsideRange && rows[6].status == OutsideRange)
  assert_true(rows[1].status == Exact && rows[1].value == Some(20.0))
  assert_true(rows[2].status == Interpolated && rows[2].value == Some(30.0))
  assert_true(rows[2].left_band == Some(1) && rows[2].right_band == Some(3))
  assert_true(rows[3].status == InvalidEndpoint && rows[3].value is None)
  assert_true(rows[4].status == InvalidEndpoint && rows[4].value is None)
  assert_true(rows[5].value == Some(80.0))
  let limited = table.resample([450.0][:], Nanometers, options={
    ..ResampleOptions::default(),
    max_gap_nm: Some(80.0),
  })
  assert_true(limited.rows[0].status == GapTooWide)
  assert_true(
    regular_wavelength_grid(0.4, 0.8, 3) == [0.4, 0.6000000000000001, 0.8],
  )
}
