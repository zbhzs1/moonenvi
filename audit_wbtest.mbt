///|
test "audit accumulates length, metadata and collection-policy issues" {
  let header = parse_header(
    sample_header(metadata="bbl = {1, 2}\nfwhm = {1, -1}\n"),
  )
  let policy = {
    ..AuditPolicy::default(),
    expected_bands: Some(3),
    require_map_info: true,
  }
  let report = header.audit(7L, policy~)
  assert_true(!report.passed())
  assert_true(report.problems.length() == 5)
  assert_true(report.problems[0].code == "length_mismatch")
  assert_true(report.problems[1].field == Some("bbl"))
  assert_true(report.problems[4].field == Some("map info"))
}

///|
test "manifest rejects ambiguous and escaping paths and continues after entry errors" {
  let text =
    #|{"version":1,"policy":{"expected_bands":2},"pairs":[
    #|{"id":"one","header":"one.hdr","payload":"good.bin"},
    #|{"id":"two","header":"missing.hdr","payload":"bad.bin"},
    #|{"id":"three","header":"three.hdr","payload":"short.bin"}]}
  let manifest = parse_audit_manifest(text)
  let results = manifest.run(
    path => {
      if path == "missing.hdr" {
        raise OutOfBounds
      }
      sample_header()
    },
    path => if path == "short.bin" { 7L } else { 8L },
    _ => "I/O error",
  )
  assert_true(results.passed == 1 && results.failed == 2)
  assert_true(results.pairs[1].io_problem == Some("I/O error"))
  guard results.pairs[2].report is Some(report) else { fail("missing report") }
  assert_true(report.problems[0].code == "length_mismatch")
  let invalid =
    #|{"version":1,"pairs":[{"id":"a","header":"../a.hdr","payload":"a.img"}]}
  guard error_of(() => parse_audit_manifest(invalid))
    is Some(InvalidField("pairs[0].header", _)) else {
    fail("expected escaping-path rejection")
  }
}
