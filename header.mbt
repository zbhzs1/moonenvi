///|
#derive(Debug)
pub suberror EnviError {
  InvalidHeader(Int32, String)
  InvalidField(String, String)
  MissingField(String)
  Unsupported(String)
  SizeOverflow
  PayloadLength(Int64, Int64)
  OutOfBounds
}

///|
#derive(Eq, Debug)
pub(all) enum Interleave {
  Bsq
  Bil
  Bip
}

///|
#derive(Eq, Debug)
pub(all) enum ByteOrder {
  LittleEndian
  BigEndian
}

///|
#derive(Eq, Debug)
pub(all) enum SampleType {
  UInt8
  Int16
  Int32
  Float32
  Float64
  Complex32
  Complex64
  UInt16
  UInt32
  Int64
  UInt64
}

///|
#derive(Debug)
pub struct Header {
  samples : Int32
  lines : Int32
  bands : Int32
  offset : Int64
  sample_type : SampleType
  interleave : Interleave
  byte_order : ByteOrder
  metadata : ReadOnlyArray[(String, String)]
}

///|
fn header_space(c : Char) -> Bool {
  c == ' ' || c == '\t' || c == '\r' || c == '\n'
}

///|
fn clean_text(text : String) -> String {
  text.trim(char_set=" \t\r\n").to_owned()
}

///|
fn core_field(key : String) -> Bool {
  match key {
    "samples"
    | "lines"
    | "bands"
    | "header offset"
    | "data type"
    | "interleave"
    | "byte order"
    | "file type" => true
    _ => false
  }
}

///|
fn header_entries(text : String) -> Array[(String, String)] raise EnviError {
  let chars = text.to_array()
  let end = chars.length()
  let mut cursor = 0
  let mut line = 1
  let entries = []
  let seen : Set[String] = Set([])
  while cursor < end && chars[cursor] != '\n' {
    cursor += 1
  }
  let magic = clean_text(String::from_array(chars[0:cursor]))
  if magic != "ENVI" && magic != "\uFEFFENVI" {
    raise InvalidHeader(1, "expected ENVI signature")
  }
  while cursor < end {
    let c = chars[cursor]
    if header_space(c) {
      if c == '\n' {
        line += 1
      }
      cursor += 1
      continue
    }
    if c == ';' {
      while cursor < end && chars[cursor] != '\n' {
        cursor += 1
      }
      continue
    }
    let entry_line = line
    let start = cursor
    while cursor < end && chars[cursor] != '=' && chars[cursor] != '\n' {
      cursor += 1
    }
    if cursor == end || chars[cursor] != '=' {
      raise InvalidHeader(entry_line, "expected key = value")
    }
    let key = clean_text(String::from_array(chars[start:cursor])).to_lower()
    if key == "" || key.contains("{") || key.contains("}") {
      raise InvalidHeader(entry_line, "invalid field name")
    }
    if seen.contains(key) {
      raise InvalidHeader(entry_line, "duplicate field: " + key)
    }
    seen.insert(key)
    cursor += 1
    while cursor < end && chars[cursor] != '\n' && header_space(chars[cursor]) {
      cursor += 1
    }
    let value_start = cursor
    if cursor < end && chars[cursor] == '{' {
      let mut depth = 0
      while cursor < end {
        let ch = chars[cursor]
        cursor += 1
        if ch == '{' {
          depth += 1
        }
        if ch == '}' {
          depth -= 1
        }
        if ch == '\n' {
          line += 1
        }
        if depth == 0 {
          break
        }
      }
      if depth != 0 {
        raise InvalidHeader(entry_line, "unclosed braced value: " + key)
      }
      let value_end = cursor
      while cursor < end && chars[cursor] != '\n' && header_space(chars[cursor]) {
        cursor += 1
      }
      if cursor < end && chars[cursor] == ';' {
        while cursor < end && chars[cursor] != '\n' {
          cursor += 1
        }
      }
      if cursor < end && chars[cursor] != '\n' {
        raise InvalidHeader(line, "trailing text after braced value")
      }
      entries.push((key, String::from_array(chars[value_start:value_end])))
    } else {
      while cursor < end && chars[cursor] != '\n' {
        cursor += 1
      }
      entries.push(
        (key, clean_text(String::from_array(chars[value_start:cursor]))),
      )
    }
  }
  entries
}

///|
fn field(fields : Map[String, String], key : String) -> String raise EnviError {
  match fields.get(key) {
    Some(value) => value
    None => raise MissingField(key)
  }
}

///|
fn decimal(key : String, value : String) -> Int64 raise EnviError {
  if value == "" {
    raise InvalidField(key, "expected unsigned decimal")
  }
  let mut n = 0L
  for c in value.to_array() {
    if c < '0' || c > '9' {
      raise InvalidField(key, "expected unsigned decimal")
    }
    let digit = (c.to_int() - '0'.to_int()).to_int64()
    if n > (9223372036854775807L - digit) / 10L {
      raise InvalidField(key, "integer exceeds Int64")
    }
    n = n * 10L + digit
  }
  n
}

///|
fn axis(fields : Map[String, String], key : String) -> Int32 raise EnviError {
  let size = decimal(key, field(fields, key))
  if size == 0L || size > 2147483647L {
    raise InvalidField(key, "expected a positive Int32 dimension")
  }
  size.to_int()
}

///|
pub fn parse_interleave(value : String) -> Interleave raise EnviError {
  match value.to_lower() {
    "bsq" => Bsq
    "bil" => Bil
    "bip" => Bip
    _ => raise InvalidField("interleave", value)
  }
}

///|
fn parse_sample_type(value : String) -> SampleType raise EnviError {
  match decimal("data type", value) {
    1L => UInt8
    2L => Int16
    3L => Int32
    4L => Float32
    5L => Float64
    6L => Complex32
    9L => Complex64
    12L => UInt16
    13L => UInt32
    14L => Int64
    15L => UInt64
    _ => raise Unsupported("ENVI data type " + value)
  }
}

///|
pub fn parse_header(text : String) -> Header raise EnviError {
  let entries = header_entries(text)
  let fields : Map[String, String] = Map([])
  let metadata = []
  for entry in entries {
    let (key, value) = entry
    if core_field(key) {
      fields[key] = value
    } else {
      metadata.push(entry)
    }
  }
  let file_type = field(fields, "file type")
  if file_type.to_lower() != "envi standard" {
    raise Unsupported("ENVI file type " + file_type)
  }
  let byte_order = match decimal("byte order", field(fields, "byte order")) {
    0L => LittleEndian
    1L => BigEndian
    _ => raise InvalidField("byte order", "expected 0 or 1")
  }
  let header = {
    samples: axis(fields, "samples"),
    lines: axis(fields, "lines"),
    bands: axis(fields, "bands"),
    offset: decimal("header offset", field(fields, "header offset")),
    sample_type: parse_sample_type(field(fields, "data type")),
    interleave: parse_interleave(field(fields, "interleave")),
    byte_order,
    metadata: ReadOnlyArray::from_array(metadata),
  }
  for entry in header.metadata {
    let (key, value) = entry
    match key {
      "file compression" | "major frame offsets" | "minor frame offsets" =>
        if value != "0" {
          raise Unsupported(key + " = " + value)
        }
      _ => ()
    }
  }
  ignore(header.file_size())
  header
}

///|
pub fn Interleave::name(self : Interleave) -> String {
  match self {
    Bsq => "bsq"
    Bil => "bil"
    Bip => "bip"
  }
}

///|
pub fn SampleType::code(self : SampleType) -> Int32 {
  match self {
    UInt8 => 1
    Int16 => 2
    Int32 => 3
    Float32 => 4
    Float64 => 5
    Complex32 => 6
    Complex64 => 9
    UInt16 => 12
    UInt32 => 13
    Int64 => 14
    UInt64 => 15
  }
}

///|
pub fn Header::encode(self : Header) -> String {
  let out = StringBuilder()
  let order = match self.byte_order {
    LittleEndian => 0
    BigEndian => 1
  }
  out.write_string("ENVI\n")
  out.write_string(
    "samples = \{self.samples}\nlines = \{self.lines}\nbands = \{self.bands}\n",
  )
  out.write_string(
    "header offset = \{self.offset}\nfile type = ENVI Standard\n",
  )
  out.write_string(
    "data type = \{self.sample_type.code()}\ninterleave = \{self.interleave.name()}\nbyte order = \{order}\n",
  )
  for entry in self.metadata {
    let (key, value) = entry
    out.write_string("\{key} = \{value}\n")
  }
  out.to_string()
}
