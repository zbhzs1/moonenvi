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
          (
            "value",
            match extreme.integer64 {
              Some(value) => Json::string(value)
              None => @json.to_json(extreme.value)
            },
          ),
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
fn parse_component(component : String) -> @envi.Component raise CommandError {
  match component {
    "real" => Real
    "imaginary" => Imaginary
    "magnitude" => Magnitude
    _ => raise Usage
  }
}

///|
fn report_stats(
  hdr : String,
  data : String,
  band : String,
  component : String,
) -> Unit raise {
  let which = parse_component(component)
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
fn report_scan(
  hdr : String,
  data : String,
  bands : String,
  component : String,
) -> Unit raise {
  if bands != "all" && bands != "good" {
    raise Usage
  }
  let quality = {
    ..@envi.QualityOptions::default(),
    component: parse_component(component),
  }
  let options = {
    ..@envi.ScanOptions::default(),
    quality,
    include_bad: bands == "all",
  }
  let header = read_header(hdr)
  let fd = open_source(data)
  defer close_source(fd)
  check_length(fd, header)
  let result = header.scan_quality(
    header.whole_window(),
    (offset, count) => source_range(fd, offset, count),
    options~,
  )
  check_length(fd, header)
  let reports = []
  for band in result.bands {
    reports.push(quality_json(band, component))
  }
  println(
    Json::object(
      Map([
        ("read_requests", Json::string(result.read_requests.to_string())),
        ("skipped_bad", @json.to_json(result.skipped_bad)),
        ("total_samples", Json::string(result.total_samples.to_string())),
        ("valid_samples", Json::string(result.valid_samples.to_string())),
        ("no_data_samples", Json::string(result.no_data_samples.to_string())),
        ("nan_samples", Json::string(result.nan_samples.to_string())),
        ("infinite_samples", Json::string(result.infinite_samples.to_string())),
        ("bands", Json::array(reports)),
      ]),
    ).stringify(),
  )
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

///|
fn report_bands(header : String) -> Unit raise {
  println(@json.to_json(read_header(header).band_catalog()).stringify())
}

///|
fn report_grid(hdr : String) -> Unit raise {
  let grid = read_header(hdr).map_grid()
  let bounds = grid.sample_bounds()
  let report = Json::object(
    Map([
      ("projection", Json::string(grid.reference.projection)),
      ("columns", @json.to_json(grid.columns)),
      ("rows", @json.to_json(grid.rows)),
      ("sample_bounds", @json.to_json(bounds)),
    ]),
  )
  println(report.stringify())
}

///|
fn map_coordinates(
  hdr : String,
  mode : String,
  first : String,
  second : String,
) -> Unit raise {
  let grid = read_header(hdr).map_grid()
  let a = @string.parse_double(first)
  let b = @string.parse_double(second)
  let report = match mode {
    "project" => @json.to_json(grid.project({ x: a, y: b, }))
    "unproject" => @json.to_json(grid.unproject({ east: a, north: b, }))
    _ => raise Usage
  }
  println(report.stringify())
}

///|
fn report_band_range(
  header : String,
  lower : String,
  upper : String,
  units : String,
) -> Unit raise {
  let catalog = read_header(header).band_catalog()
  let selected = catalog.between(
    @string.parse_double(lower),
    @string.parse_double(upper),
    @envi.parse_wavelength_unit(units),
  )
  println(@json.to_json(selected).stringify())
}

///|
extern "js" fn write_stdout(text : String) -> Unit =
  #| text => { process.stdout.write(text); }

///|
fn export_spectrum(
  hdr : String,
  data : String,
  sx : String,
  sy : String,
  format : String,
  mode : String,
) -> Unit raise {
  if format != "json" && format != "csv" {
    raise Usage
  }
  let defaults = @envi.SpectrumOptions::default()
  let options = match mode {
    "raw" => defaults
    "calibrated" => { ..defaults, apply_gain_offset: true, }
    "good" => { ..defaults, include_bad: false, }
    _ => raise Usage
  }
  let table = load_spectrum(hdr, data, sx, sy, options)
  if format == "csv" {
    write_stdout(table.csv())
  } else {
    println(@json.to_json(table).stringify())
  }
}

///|
fn load_spectrum(
  hdr : String,
  data : String,
  sx : String,
  sy : String,
  options : @envi.SpectrumOptions,
) -> @envi.SpectrumTable raise {
  let (x, y) = (@string.parse_int(sx), @string.parse_int(sy))
  let header = read_header(hdr)
  let fd = open_source(data)
  defer close_source(fd)
  check_length(fd, header)
  let table = header.spectrum_table(
    x,
    y,
    (offset, count) => source_range(fd, offset, count),
    options~,
  )
  check_length(fd, header)
  table
}

///|
fn report_resample(args : ArrayView[String]) -> Unit raise {
  guard args is [hdr, data, x, y, first, last, count, unit, .. rest] else {
    raise Usage
  }
  let default = @envi.ResampleOptions::default()
  let options = match rest {
    [] => default
    [mode] => { ..default, mode: resample_mode(mode), }
    [mode, gap] =>
      {
        ..default,
        mode: resample_mode(mode),
        max_gap_nm: Some(@string.parse_double(gap)),
      }
    _ => raise Usage
  }
  let targets = @envi.regular_wavelength_grid(
    @string.parse_double(first),
    @string.parse_double(last),
    @string.parse_int(count),
  )
  let spectrum = load_spectrum(
    hdr,
    data,
    x,
    y,
    @envi.SpectrumOptions::default(),
  )
  let result = spectrum.resample(
    targets[:],
    @envi.parse_wavelength_unit(unit),
    options~,
  )
  println(@json.to_json(result).stringify())
}

///|
fn resample_mode(value : String) -> @envi.ResampleMode raise CommandError {
  match value {
    "raw" => Raw
    "calibrated" => GainOffset
    _ => raise Usage
  }
}
