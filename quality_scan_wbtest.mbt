///|
test "window scan enforces a shared budget before any I/O" {
  let raster = Raster::open(
    sample_header(
      samples=2,
      lines=2,
      bands=3,
      metadata="bbl = {1, 0, 1}\ndata ignore value = 0\n",
    ),
    b"\x00\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b",
  )
  let header = raster.header()
  let mut calls = 0L
  let read : (Int64, Int32) -> Bytes raise = (offset, count) => {
    calls += 1L
    let i = offset.to_int()
    raster.payload()[i:i + count].to_owned()
  }
  let quality = { ..QualityOptions::default(), max_reads: 4, }
  let options = { ..ScanOptions::default(), quality, }
  let attempt = Ok(header.scan_quality(header.whole_window(), read, options~)) catch {
    error => Err(error)
  }
  guard attempt is Err(InvalidField("quality limits", _)) else {
    fail("expected aggregate read budget rejection")
  }
  assert_true(calls == 0L)
  let result = header.scan_quality(header.whole_window(), read, options={
    ..options,
    include_bad: false,
  })
  assert_true(result.read_requests == 4L && calls == 4L)
  assert_true(
    result.total_samples == 8L &&
    result.valid_samples == 7L &&
    result.no_data_samples == 1L,
  )
  assert_true(result.skipped_bad == 1 && result.bands[1].band == 2)
}

///|
test "scan with all bands excluded reports zero samples" {
  let header = parse_header(sample_header(bands=2, metadata="bbl = {0, 0}\n"))
  let report = header.scan_quality(
    header.whole_window(),
    (_, _) => fail("an excluded band should not be read"),
    options={ ..ScanOptions::default(), include_bad: false, },
  )
  assert_true(
    report.skipped_bad == 2 &&
    report.total_samples == 0L &&
    report.read_requests == 0L,
  )
}
