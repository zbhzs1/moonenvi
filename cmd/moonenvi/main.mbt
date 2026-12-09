///|
#derive(Debug)
suberror CommandError {
  Usage
  InputLength(Int64, Int64)
  InputIo(String)
}

///|
let help : String =
  #|Usage:
  #|  moonenvi validate <input.hdr> <input-data>
  #|  moonenvi validate-strict <input.hdr> <input-data>
  #|  moonenvi rewrite <input.hdr> <input-data> <output.hdr> <output-data>
  #|  moonenvi convert <input.hdr> <input-data> <output.hdr> <output-data> <bsq|bil|bip> <little|big>
  #|  moonenvi spectrum <input.hdr> <input-data> <x> <y>
  #|  moonenvi crop <input.hdr> <input-data> <output.hdr> <output-data> <x> <y> <width> <height> <all|band,band,...>
  #|  moonenvi stats <input.hdr> <input-data> <band> [real|imaginary|magnitude]
  #|  moonenvi scan <input.hdr> <input-data> <all|good> [real|imaginary|magnitude]
  #|  moonenvi audit <manifest.json>
  #|  moonenvi compare <left.hdr> <left-data> <right.hdr> <right-data>
  #|  moonenvi bands <input.hdr> [<lower> <upper> <unit>]
  #|  moonenvi extract <input.hdr> <input-data> <x> <y> <json|csv> [raw|calibrated|good]
  #|  moonenvi grid <input.hdr> [<project|unproject> <first> <second>]
  #|  moonenvi resample <input.hdr> <input-data> <x> <y> <first> <last> <count> <unit> [raw|calibrated [max-gap-nm]]
  #|  moonenvi crop-map <input.hdr> <input-data> <output.hdr> <output-data> <west> <south> <east> <north> <all|band,band,...>

///|
extern "js" fn read_bounded(path : String, limit : Int32) -> Bytes =
  #| (path, limit) => globalThis.moonenviIO.read(path, limit)

///|
extern "js" fn argc() -> Int32 =
  #| () => process.argv.length - 2

///|
extern "js" fn arg(i : Int32) -> String =
  #| i => process.argv[i + 2]

///|
extern "js" fn error_message(message : String, code : Int32) -> Unit =
  #| (message, code) => { console.error(message); process.exitCode = code; }

///|
extern "js" fn partial_failure() -> Unit =
  #| () => { process.exitCode = 1; }

///|
extern "js" fn open_source(path : String) -> Int32 =
  #| path => globalThis.moonenviIO.openSource(path)

///|
extern "js" fn source_length(fd : Int32) -> Int64 =
  #| fd => globalThis.moonenviIO.sourceLength(fd)

///|
extern "js" fn source_range(fd : Int32, offset : Int64, count : Int32) -> Bytes =
  #| (fd, offset, count) => globalThis.moonenviIO.sourceRange(fd, offset, count)

///|
extern "js" fn close_source(fd : Int32) -> Unit =
  #| fd => globalThis.moonenviIO.closeSource(fd)

///|
extern "js" fn start_transfer(path : String, size : Int64) -> Unit =
  #| (path, size) => globalThis.moonenviIO.startTransfer(path, size)

///|
extern "js" fn write_at(offset : Int64, bytes : Bytes) -> Unit =
  #| (offset, bytes) => globalThis.moonenviIO.writeAt(offset, bytes)

///|
extern "js" fn finish_transfer(path : String, bytes : Bytes) -> Unit =
  #| (path, bytes) => globalThis.moonenviIO.finishTransfer(path, bytes)

///|
fn read_header(path : String) -> @envi.Header raise {
  @envi.parse_header(@utf8.decode(read_bounded(path, 1048576)))
}

///|
fn check_length(fd : Int32, header : @envi.Header) -> Unit raise {
  let expected = header.file_size()
  let actual = source_length(fd)
  if expected != actual {
    raise InputLength(expected, actual)
  }
}

///|
fn report_validation(hdr : String, data : String, strict : Bool) -> Unit raise {
  let header = read_header(hdr)
  let fd = open_source(data)
  defer close_source(fd)
  check_length(fd, header)
  if strict {
    header.validate_metadata()
  }
  println(
    "OK \{header.samples}x\{header.lines}x\{header.bands} \{header.interleave.name()} type=\{header.sample_type.code()} bytes=\{source_length(fd)}",
  )
}

///|
fn crop(
  header : @envi.Header,
  data : String,
  output_hdr : String,
  output_data : String,
  window : @envi.Window,
  bands : String,
) -> Unit raise {
  let plan = if bands == "all" {
    header.plan_crop_transfer(window)
  } else {
    let index = bands
      .split(",")
      .to_array()
      .map(piece => @string.parse_int(piece))
    header.plan_crop_transfer(window, bands=index[:])
  }
  let fd = open_source(data)
  defer close_source(fd)
  check_length(fd, header)
  start_transfer(output_data, plan.output.file_size())
  plan.execute((offset, count) => source_range(fd, offset, count), (
    offset,
    bytes,
  ) => write_at(offset, bytes.to_owned()))
  check_length(fd, header)
  finish_transfer(output_hdr, @utf8.encode(plan.output.encode()))
}

///|
fn spectrum(hdr : String, data : String, x : Int32, y : Int32) -> Unit raise {
  let header = read_header(hdr)
  let fd = open_source(data)
  defer close_source(fd)
  check_length(fd, header)
  let bytes = header.read_spectrum(x, y, (offset, count) => {
    source_range(fd, offset, count)
  })
  check_length(fd, header)
  let digits = "0123456789abcdef".to_array()
  let hex = StringBuilder()
  for byte in bytes {
    let n = byte.to_int()
    hex.write_char(digits[n >> 4])
    hex.write_char(digits[n & 15])
  }
  let order = match header.byte_order {
    LittleEndian => "little"
    BigEndian => "big"
  }
  println(
    "type=\{header.sample_type.code()} order=\{order} bands=\{header.bands} bytes=\{hex.to_string()}",
  )
}

///|
fn transfer(
  header : @envi.Header,
  data : String,
  output_hdr : String,
  output_data : String,
  layout : @envi.Interleave,
  order : @envi.ByteOrder,
  max_tile_bytes~ : Int32 = 4194304,
) -> Unit raise {
  let plan = header.plan_transfer(layout, order, max_tile_bytes~)
  let fd = open_source(data)
  defer close_source(fd)
  check_length(fd, header)
  start_transfer(output_data, plan.output.file_size())
  plan.execute((offset, count) => source_range(fd, offset, count), (
    offset,
    bytes,
  ) => write_at(offset, bytes.to_owned()))
  check_length(fd, header)
  finish_transfer(output_hdr, @utf8.encode(plan.output.encode()))
}

///|
fn parse_order(value : String) -> @envi.ByteOrder raise CommandError {
  match value {
    "little" => @envi.LittleEndian
    "big" => @envi.BigEndian
    _ => raise Usage
  }
}

///|
fn run() -> Unit raise {
  match Array::makei(argc(), arg)[:] {
    ["validate", hdr, data] => report_validation(hdr, data, false)
    ["validate-strict", hdr, data] => report_validation(hdr, data, true)
    ["audit", manifest] => report_batch(manifest)
    ["bands", hdr] => report_bands(hdr)
    ["bands", hdr, lower, upper, units] =>
      report_band_range(hdr, lower, upper, units)
    ["grid", hdr] => report_grid(hdr)
    ["resample", .. arguments] => report_resample(arguments)
    ["grid", hdr, mode, first, second] =>
      map_coordinates(hdr, mode, first, second)
    ["extract", hdr, data, x, y, format] =>
      export_spectrum(hdr, data, x, y, format, "raw")
    ["extract", hdr, data, x, y, format, mode] =>
      export_spectrum(hdr, data, x, y, format, mode)
    ["compare", lhs, left, rhs, right] =>
      report_comparison(lhs, left, rhs, right)
    ["stats", hdr, data, band] => report_stats(hdr, data, band, "real")
    ["stats", hdr, data, band, component] =>
      report_stats(hdr, data, band, component)
    ["scan", hdr, data, bands] => report_scan(hdr, data, bands, "real")
    ["scan", hdr, data, bands, component] =>
      report_scan(hdr, data, bands, component)
    ["rewrite", hdr, data, output_hdr, output_data] => {
      let header = read_header(hdr)
      transfer(
        header,
        data,
        output_hdr,
        output_data,
        header.interleave,
        header.byte_order,
      )
    }
    ["convert", hdr, data, output_hdr, output_data, interleave, byte_order] => {
      let layout = @envi.parse_interleave(interleave)
      let order = parse_order(byte_order)
      transfer(read_header(hdr), data, output_hdr, output_data, layout, order)
    }
    ["--help"] | ["-h"] => println(help)
    ["spectrum", hdr, data, x, y] =>
      spectrum(hdr, data, @string.parse_int(x), @string.parse_int(y))
    ["crop", hdr, data, output_hdr, output_data, x, y, width, height, bands] => {
      let window : @envi.Window = {
        x: @string.parse_int(x),
        y: @string.parse_int(y),
        width: @string.parse_int(width),
        height: @string.parse_int(height),
      }
      crop(read_header(hdr), data, output_hdr, output_data, window, bands)
    }
    [
      "crop-map",
      hdr,
      data,
      output_hdr,
      output_data,
      west,
      south,
      east,
      north,
      bands,
    ] => {
      let header = read_header(hdr)
      let bounds : @envi.MapBounds = {
        west: @string.parse_double(west),
        south: @string.parse_double(south),
        east: @string.parse_double(east),
        north: @string.parse_double(north),
      }
      let window = header.map_grid().window(bounds)
      crop(header, data, output_hdr, output_data, window, bands)
    }
    _ => raise Usage
  }
}

///|
fn main {
  run() catch {
    Usage => error_message(help, 2)
    error => error_message(@debug.to_string(error), 1)
  }
}
