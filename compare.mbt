///|
#derive(Debug)
pub(all) struct CompareOptions {
  max_tile_bytes : Int32
  max_examples : Int32
  compare_metadata : Bool
  compare_prefix : Bool
}

///|
pub fn CompareOptions::default() -> CompareOptions {
  {
    max_tile_bytes: 4194304,
    max_examples: 16,
    compare_metadata: true,
    compare_prefix: true,
  }
}

///|
#derive(Debug, ToJson)
pub struct SampleMismatch {
  x : Int32
  y : Int32
  band : Int32
  left : String
  right : String
}

///|
#derive(Debug)
pub struct RasterComparison {
  compared_samples : Int64
  different_samples : Int64
  different_prefix_bytes : Int64?
  header_problems : Array[Diagnostic]
  examples : Array[SampleMismatch]
}

///|
pub fn RasterComparison::equal(self : RasterComparison) -> Bool {
  self.different_samples == 0L &&
  self.header_problems.length() == 0 &&
  self.different_prefix_bytes.unwrap_or(0L) == 0L
}

///|
pub impl ToJson for RasterComparison with fn to_json(self) {
  Json::object(
    Map([
      ("equal", Json::boolean(self.equal())),
      ("compared_samples", Json::string(self.compared_samples.to_string())),
      ("different_samples", Json::string(self.different_samples.to_string())),
      (
        "different_prefix_bytes",
        optional_json(self.different_prefix_bytes.map(n => n.to_string())),
      ),
      ("header_problems", @json.to_json(self.header_problems)),
      ("examples", @json.to_json(self.examples)),
    ]),
  )
}

///|
fn compare_headers(
  left : Header,
  right : Header,
  compare_metadata : Bool,
) -> Array[Diagnostic] {
  let problems = []
  for
    item in [
      ("samples", left.samples, right.samples),
      ("lines", left.lines, right.lines),
      ("bands", left.bands, right.bands),
      ("data type", left.sample_type.code(), right.sample_type.code()),
    ] {
    let (key, a, b) = item
    if a != b {
      problems.push(
        diagnostic("header_mismatch", Some(key), "left \{a}, right \{b}"),
      )
    }
  }
  if !compare_metadata {
    return problems
  }
  let rhs : Map[String, String] = Map([])
  for entry in right.metadata {
    let (key, value) = entry
    rhs[key] = value
  }
  for entry in left.metadata {
    let (key, value) = entry
    match rhs.get(key) {
      Some(other) =>
        if value != other {
          problems.push(
            diagnostic("metadata_mismatch", Some(key), "field values differ"),
          )
        }
      None =>
        problems.push(
          diagnostic(
            "metadata_missing",
            Some(key),
            "field is missing on the right",
          ),
        )
    }
    rhs.remove(key)
  }
  let extra = []
  for key, _ in rhs {
    extra.push(key)
  }
  extra.sort()
  for key in extra {
    problems.push(
      diagnostic("metadata_missing", Some(key), "field is missing on the left"),
    )
  }
  problems
}

///|
fn compare_prefixes(
  left : Header,
  right : Header,
  max_bytes : Int32,
  read_left : (Int64, Int32) -> Bytes raise,
  read_right : (Int64, Int32) -> Bytes raise,
) -> Int64 raise {
  let common = @cmp.minimum(left.offset, right.offset)
  let mut differences = @cmp.maximum(left.offset, right.offset) - common
  let mut at = 0L
  while at < common {
    let n = @cmp.minimum(max_bytes.to_int64(), common - at).to_int()
    let l = read_range(read_left, at, n)
    let r = read_range(read_right, at, n)
    for i in 0..<n {
      if l[i] != r[i] {
        differences += 1L
      }
    }
    at += n.to_int64()
  }
  differences
}

///|
fn hex_byte(out : StringBuilder, value : Byte) -> Unit {
  let b = value.to_int()
  let a = b >> 4
  let z = b & 15
  out.write_char((if a < 10 { 48 + a } else { 87 + a }).unsafe_to_char())
  out.write_char((if z < 10 { 48 + z } else { 87 + z }).unsafe_to_char())
}

///|
pub fn wire_hex(bytes : BytesView) -> String {
  let out = StringBuilder()
  for byte in bytes {
    hex_byte(out, byte)
  }
  out.to_string()
}

///|
fn compare_sample_at(
  a : Bytes,
  b : Bytes,
  start : Int32,
  width : Int32,
  lane : Int32,
  swap : Bool,
) -> Bool {
  for i in 0..<width {
    let other = if swap { endian_index(i, lane) } else { i }
    if a[start + i] != b[start + other] {
      return false
    }
  }
  true
}

///|
fn sample_hex(
  bytes : Bytes,
  start : Int32,
  width : Int32,
  lane : Int32,
  order : ByteOrder,
) -> String {
  let out = StringBuilder()
  for i in 0..<width {
    let at = if order == LittleEndian { endian_index(i, lane) } else { i }
    hex_byte(out, bytes[start + at])
  }
  out.to_string()
}

///|
fn compare_tile(
  left : Header,
  right : Header,
  w : Window,
  a : Bytes,
  b : Bytes,
  examples : Array[SampleMismatch],
  max_examples : Int32,
) -> Int64 {
  let width = left.sample_type.width()
  let lane = left.sample_type.endian_lane_width()
  let swap = left.byte_order != right.byte_order
  let mut different = 0L
  for band in 0..<left.bands {
    for row in 0..<w.height {
      for col in 0..<w.width {
        let start = ((band * w.height + row) * w.width + col) * width
        if !compare_sample_at(a, b, start, width, lane, swap) {
          different += 1L
          if examples.length() < max_examples {
            examples.push({
              x: w.x + col,
              y: w.y + row,
              band,
              left: sample_hex(a, start, width, lane, left.byte_order),
              right: sample_hex(b, start, width, lane, right.byte_order),
            })
          }
        }
      }
    }
  }
  different
}

///|
/// Verifies sample bits independently of layout and order. Metadata uses
/// exact field values and prefix bytes are optional. A shape or type mismatch
/// returns diagnostics before invoking either byte reader.
pub fn compare_rasters(
  left : Header,
  right : Header,
  read_left : (Int64, Int32) -> Bytes raise,
  read_right : (Int64, Int32) -> Bytes raise,
  options~ : CompareOptions = CompareOptions::default(),
) -> RasterComparison raise {
  let header_problems = compare_headers(left, right, options.compare_metadata)
  if left.samples != right.samples ||
    left.lines != right.lines ||
    left.bands != right.bands ||
    left.sample_type != right.sample_type {
    return {
      compared_samples: 0L,
      different_samples: 0L,
      different_prefix_bytes: None,
      header_problems,
      examples: [],
    }
  }
  if options.max_examples < 0 || options.max_examples > 10000 {
    raise InvalidField("comparison", "max_examples must be between 0 and 10000")
  }
  let tile = left.plan_transfer(
    Bsq,
    left.byte_order,
    max_tile_bytes=options.max_tile_bytes,
  )
  let different_prefix_bytes = if options.compare_prefix {
    Some(
      compare_prefixes(
        left,
        right,
        options.max_tile_bytes,
        read_left,
        read_right,
      ),
    )
  } else {
    None
  }
  let limits = {
    max_bytes: tile.max_tile_bytes,
    max_requests: tile.max_tile_bytes,
  }
  let examples = []
  let mut different = 0L
  let mut y = 0
  while y < left.lines {
    let height = @cmp.minimum(tile.tile_height, left.lines - y)
    let mut x = 0
    while x < left.samples {
      let width = @cmp.minimum(tile.tile_width, left.samples - x)
      let w = { x, y, width, height, }
      let a = left.plan_window(w, limits~).read(read_left)
      let b = right.plan_window(w, limits~).read(read_right)
      different += compare_tile(
        left,
        right,
        w,
        a,
        b,
        examples,
        options.max_examples,
      )
      x += width
    }
    y += height
  }
  {
    compared_samples: left.samples.to_int64() *
    left.lines.to_int64() *
    left.bands.to_int64(),
    different_samples: different,
    different_prefix_bytes,
    header_problems,
    examples,
  }
}
