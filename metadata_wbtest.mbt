///|
test "crop updates an ENVI tie point and permutes per-band metadata" {
  let h = parse_header(
    sample_header(
      samples=4,
      lines=3,
      bands=3,
      metadata="band names = {Red, Green, Blue}\nwavelength = {650, 540, 470}\nwavelength units = Nanometers\nbbl = {1, 0, 1}\nmap info = {UTM, 2, 3, 500000, 4000000, 30, 20, 12, North, WGS-84}\ndefault bands = {1, 2, 3}\n",
    ),
  )
  let p = h.plan_window(
    { x: 2, y: 1, width: 2, height: 1, },
    bands=[2, 0, 1][:],
  )
  let out = parse_header(p.output_header().encode())
  assert_true(out.lookup("band names") == Some("{Blue, Red, Green}"))
  assert_true(out.lookup("wavelength") == Some("{470, 650, 540}"))
  assert_true(out.lookup("bbl") == Some("{1, 1, 0}"))
  assert_true(out.lookup("default bands") == Some("{2, 3, 1}"))
  guard out.map_reference() is Some(reference) else { fail("missing map info") }
  assert_true(reference.east == 500030.0)
  assert_true(reference.north == 4000020.0)
  assert_true(reference.sample == 1.0 && reference.line == 1.0)
  let subset = h.plan_window(h.whole_window(), bands=[2, 0][:]).output_header()
  assert_true(subset.lookup("default bands") is None)
}

///|
test "crop advances parent image coordinates and preserves pixel spacing" {
  let h = parse_header(
    sample_header(
      samples=4,
      lines=3,
      metadata="x start = 100\ny start = -2\npixel size = {30, 30}\n",
    ),
  )
  let w = { x: 2, y: 1, width: 2, height: 2, }
  let result = h.plan_window(w).output_header()
  assert_true(result.lookup("x start") == Some("102"))
  assert_true(result.lookup("y start") == Some("-1"))
  assert_true(result.lookup("pixel size") == Some("{30, 30}"))
  let extreme = parse_header(
    sample_header(
      samples=4,
      lines=3,
      metadata="x start = 9223372036854775807\n",
    ),
  )
  guard error_of(() => extreme.plan_window(w).output_header())
    is Some(InvalidField("x start", _)) else {
    fail("crop origin overflow accepted")
  }
}

///|
test "reject malformed band metadata and unsupported crop georeferences" {
  let bad = parse_header(sample_header(metadata="wavelength = {10}\n"))
  guard error_of(() => bad.validate_metadata())
    is Some(InvalidField("wavelength", _)) else {
    fail("expected list cardinality error")
  }
  let w = { x: 1, y: 0, width: 1, height: 1, }
  let rotated = parse_header(
    sample_header(metadata="map info = {UTM, 1, 1, 3, 4, 9, 9, rotation=10}\n"),
  )
  guard error_of(() => rotated.plan_window(w).output_header())
    is Some(Unsupported(_)) else {
    fail("expected rotated crop rejection")
  }
  let rpc = parse_header(sample_header(metadata="rpc info = {1, 2, 3}\n"))
  guard error_of(() => rpc.plan_window(w).output_header())
    is Some(Unsupported(_)) else {
    fail("expected RPC crop rejection")
  }
}

///|
test "crop keeps the source image origin when ENVI start fields default to zero" {
  let h = parse_header(
    sample_header(samples=5, lines=4, metadata="y start = 20\n"),
  )
  let source = h
    .plan_window({ x: 2, y: 1, width: 3, height: 3, })
    .output_header()
  let crop = parse_header(source.encode())
  assert_true(crop.lookup("x start") == Some("2"))
  assert_true(crop.lookup("y start") == Some("21"))
  let again = crop
    .plan_window({ x: 1, y: 1, width: 1, height: 1, })
    .output_header()
  assert_true(again.lookup("x start") == Some("3"))
  assert_true(again.lookup("y start") == Some("22"))
}
