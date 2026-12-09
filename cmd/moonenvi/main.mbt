///|
#derive(Debug)
suberror CommandError {
  Usage
  InputLength(Int64, Int64)
}

///|
let help : String =
  #|Usage:
  #|  moonenvi validate <input.hdr> <input-data>
  #|  moonenvi rewrite <input.hdr> <input-data> <output.hdr> <output-data>
  #|  moonenvi convert <input.hdr> <input-data> <output.hdr> <output-data> <bsq|bil|bip> <little|big>
  #|  moonenvi spectrum <input.hdr> <input-data> <x> <y>

///|
extern "js" fn read_bounded(path : String, limit : Int32) -> Bytes =
  #| (path, limit) => globalThis.moonenviIO.read(path, limit)

///|
extern "js" fn write_pair(
  header : String,
  text : Bytes,
  data : String,
  payload : Bytes,
) -> Unit =
  #| (header, text, data, payload) => globalThis.moonenviIO.writePair(header, text, data, payload)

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
fn spectrum(hdr : String, data : String, x : Int32, y : Int32) -> Unit raise {
  let header = @envi.parse_header(@utf8.decode(read_bounded(hdr, 1048576)))
  let expected = header.file_size()
  let fd = open_source(data)
  defer close_source(fd)
  let actual = source_length(fd)
  if expected != actual {
    raise InputLength(expected, actual)
  }
  let bytes = header.read_spectrum(x, y, (offset, count) => {
    source_range(fd, offset, count)
  })
  let final_length = source_length(fd)
  if expected != final_length {
    raise InputLength(expected, final_length)
  }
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
fn open_pair(header : String, data : String) -> @envi.Raster raise {
  let text = @utf8.decode(read_bounded(header, 1048576))
  let bytes = read_bounded(data, 268435456)
  @envi.Raster::open(text, bytes)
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
fn save(raster : @envi.Raster, header : String, data : String) -> Unit {
  write_pair(
    header,
    @utf8.encode(raster.header().encode()),
    data,
    raster.payload(),
  )
}

///|
fn run() -> Unit raise {
  match Array::makei(argc(), arg)[:] {
    ["validate", hdr, data] => {
      let raster = open_pair(hdr, data)
      let h = raster.header()
      println(
        "OK \{h.samples}x\{h.lines}x\{h.bands} \{h.interleave.name()} type=\{h.sample_type.code()} bytes=\{raster.payload().length()}",
      )
    }
    ["rewrite", hdr, data, output_hdr, output_data] =>
      save(open_pair(hdr, data), output_hdr, output_data)
    ["convert", hdr, data, output_hdr, output_data, interleave, byte_order] => {
      let layout = @envi.parse_interleave(interleave)
      let order = parse_order(byte_order)
      save(
        open_pair(hdr, data).convert_layout(layout, order),
        output_hdr,
        output_data,
      )
    }
    ["--help"] | ["-h"] => println(help)
    ["spectrum", hdr, data, x, y] =>
      spectrum(hdr, data, @string.parse_int(x), @string.parse_int(y))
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
