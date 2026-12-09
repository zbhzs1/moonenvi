///|
extern "js" fn manifest_entry(
  manifest : String,
  path : String,
  kind : String,
) -> String =
  #| (manifest, path, kind) => globalThis.moonenviIO.manifestEntry(manifest, path, kind)

///|
fn unwrap_entry(result : String) -> StringView raise CommandError {
  let tail = result[1:]
  if result.has_prefix("O") {
    tail
  } else {
    raise InputIo(tail.to_owned())
  }
}

///|
fn describe_manifest_error(error : Error) -> String {
  match error {
    InputIo(details) => details
    _ => @debug.to_string(error)
  }
}

///|
fn report_batch(path : String) -> Unit raise {
  let manifest = @envi.parse_audit_manifest(
    @utf8.decode(read_bounded(path, 4194304)),
  )
  let result = manifest.run(
    header => unwrap_entry(manifest_entry(path, header, "header")).to_owned(),
    payload => {
      @string.parse_int64(
        unwrap_entry(manifest_entry(path, payload, "payload")),
      )
    },
    describe_manifest_error,
  )
  println(@json.to_json(result).stringify())
  if result.failed > 0 {
    partial_failure()
  }
}

///|
fn extrema_json(value : @envi.Extrema?) -> Json {
  match value {
    Some(extreme) =>
      Json::object(
        Map([
          ("value", @json.to_json(extreme.value)),
          ("x", @json.to_json(extreme.position.x)),
          ("y", @json.to_json(extreme.position.y)),
        ]),
      )
    None => Json::null()
  }
}

///|
fn[A : ToJson] nullable(value : A?) -> Json {
  match value {
    Some(value) => @json.to_json(value)
    None => Json::null()
  }
}

///|
fn quality_json(stat : @envi.BandQuality, component : String) -> Json {
  Json::object(
    Map([
      ("band", @json.to_json(stat.band)),
      ("component", Json::string(component)),
      ("visited", Json::string(stat.visited.to_string())),
      ("valid", Json::string(stat.valid.to_string())),
      ("no_data", Json::string(stat.no_data.to_string())),
      ("nan", Json::string(stat.nan.to_string())),
      ("infinite", Json::string(stat.infinite.to_string())),
      ("minimum", extrema_json(stat.minimum)),
      ("maximum", extrema_json(stat.maximum)),
      ("mean", nullable(stat.mean)),
      ("standard_deviation", nullable(stat.stddev)),
      ("label", nullable(stat.label)),
      ("wavelength", nullable(stat.wavelength)),
      ("wavelength_units", nullable(stat.wavelength_units)),
      ("bad_band", Json::boolean(stat.bad_band)),
    ]),
  )
}

///|
fn report_stats(
  hdr : String,
  data : String,
  band : String,
  component : String,
) -> Unit raise {
  let which : @envi.Component = match component {
    "real" => Real
    "imaginary" => Imaginary
    "magnitude" => Magnitude
    _ => raise Usage
  }
  let header = read_header(hdr)
  let fd = open_source(data)
  defer close_source(fd)
  check_length(fd, header)
  let stat = header.inspect_band(
    header.whole_window(),
    @string.parse_int(band),
    (offset, count) => source_range(fd, offset, count),
    options={ ..@envi.QualityOptions::default(), component: which, },
  )
  check_length(fd, header)
  println(quality_json(stat, component).stringify())
}

///|
fn report_comparison(
  lhs : String,
  left : String,
  rhs : String,
  right : String,
) -> Unit raise {
  let a = read_header(lhs)
  let b = read_header(rhs)
  let a_fd = open_source(left)
  defer close_source(a_fd)
  let b_fd = open_source(right)
  defer close_source(b_fd)
  check_length(a_fd, a)
  check_length(b_fd, b)
  let report = @envi.compare_rasters(
    a,
    b,
    (offset, count) => source_range(a_fd, offset, count),
    (offset, count) => source_range(b_fd, offset, count),
  )
  check_length(a_fd, a)
  check_length(b_fd, b)
  println(@json.to_json(report).stringify())
  if !report.equal() {
    partial_failure()
  }
}
