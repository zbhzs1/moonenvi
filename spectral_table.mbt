///|
#derive(Debug)
pub(all) struct SpectrumOptions {
  include_bad : Bool
  max_bytes : Int32
  max_rows : Int32
  apply_gain_offset : Bool
}

///|
pub fn SpectrumOptions::default() -> SpectrumOptions {
  {
    include_bad: true,
    max_bytes: 1048576,
    max_rows: 100000,
    apply_gain_offset: false,
  }
}

///|
pub struct SpectrumRow {
  band : BandDescriptor
  sample : Sample
  real : Double
  imaginary : Double?
  no_data : Bool
  calibrated : Double?
  original_bits : String
}

///|
pub struct SpectrumTable {
  x : Int32
  y : Int32
  units : String?
  sample_type : SampleType
  byte_order : ByteOrder
  rows : ReadOnlyArray[SpectrumRow]
}

///|
fn calibrated_value(
  band : BandDescriptor,
  raw : Double,
  invalid : Bool,
  apply : Bool,
) -> Double? {
  if !apply || invalid || !raw.is_finite() {
    return None
  }
  if band.gain is None && band.offset is None {
    return None
  }
  let transformed = raw * band.gain.unwrap_or(1.0) + band.offset.unwrap_or(0.0)
  if transformed.is_finite() {
    Some(transformed)
  } else {
    None
  }
}

///|
pub fn Header::spectrum_table(
  self : Header,
  x : Int32,
  y : Int32,
  read : (Int64, Int32) -> Bytes raise,
  options~ : SpectrumOptions = SpectrumOptions::default(),
) -> SpectrumTable raise {
  let catalog = self.band_catalog(max_bands=options.max_rows)
  let complex = self.is_complex()
  if complex && options.apply_gain_offset {
    raise Unsupported("linear calibration of complex samples")
  }
  let marker = self.ignore_marker(true)
  let bytes = self.read_spectrum(x, y, read, max_bytes=options.max_bytes)
  let width = self.sample_type.width()
  let rows = []
  for band in catalog.entries {
    if band.bad && !options.include_bad {
      continue
    }
    let start = band.index * width
    let sample = decode_at(self.sample_type, self.byte_order, bytes[:], start)
    let (real, imaginary) = sample.components()
    let no_data = match marker {
      Some(value) => value.matches(sample, real, imaginary)
      None => false
    }
    rows.push({
      band,
      sample,
      real,
      imaginary: if complex {
        Some(imaginary)
      } else {
        None
      },
      no_data,
      calibrated: calibrated_value(
        band,
        real,
        no_data,
        options.apply_gain_offset,
      ),
      original_bits: wire_hex(bytes[start:start + width]),
    })
  }
  {
    x,
    y,
    units: catalog.units,
    sample_type: self.sample_type,
    byte_order: self.byte_order,
    rows: ReadOnlyArray::from_array(rows),
  }
}

///|
fn display_numeric(value : Double?) -> String {
  match value {
    None => ""
    Some(value) if value.is_nan() => "nan"
    Some(value) if value.is_pos_inf() => "inf"
    Some(value) if value.is_neg_inf() => "-inf"
    Some(value) => value.to_string()
  }
}

///|
fn csv_field(out : StringBuilder, value : String) -> Unit {
  if !value.contains(",") &&
    !value.contains("\"") &&
    !value.contains("\r") &&
    !value.contains("\n") {
    out.write_string(value)
    return
  }
  out.write_char('"')
  for c in value {
    if c == '"' {
      out.write_char('"')
    }
    out.write_char(c)
  }
  out.write_char('"')
}

///|
pub fn SpectrumTable::csv(self : SpectrumTable) -> String {
  let out = StringBuilder()
  out.write_string(
    "x,y,band,name,wavelength,units,fwhm,bad_band,no_data,real,imaginary,calibrated,type,byte_order,wire_hex\r\n",
  )
  let byte_order = if self.byte_order == LittleEndian {
    "little"
  } else {
    "big"
  }
  for row in self.rows {
    let fields = [
      self.x.to_string(),
      self.y.to_string(),
      row.band.index.to_string(),
      row.band.name.unwrap_or(""),
      display_numeric(row.band.wavelength),
      self.units.unwrap_or(""),
      display_numeric(row.band.fwhm),
      if row.band.bad {
        "true"
      } else {
        "false"
      },
      if row.no_data {
        "true"
      } else {
        "false"
      },
      row.sample.integer64_decimal().unwrap_or(display_numeric(Some(row.real))),
      display_numeric(row.imaginary),
      display_numeric(row.calibrated),
      self.sample_type.code().to_string(),
      byte_order,
      row.original_bits,
    ]
    for index, field in fields {
      if index > 0 {
        out.write_char(',')
      }
      csv_field(out, field)
    }
    out.write_string("\r\n")
  }
  out.to_string()
}

///|
fn finite_json(value : Double?) -> Json {
  match value {
    Some(value) if value.is_finite() => @json.to_json(value)
    Some(value) => Json::string(display_numeric(Some(value)))
    None => Json::null()
  }
}

///|
pub impl ToJson for SpectrumTable with fn to_json(self) {
  let rows = []
  for row in self.rows {
    rows.push(
      Json::object(
        Map([
          ("band", @json.to_json(row.band.index)),
          ("name", optional_json(row.band.name)),
          ("wavelength", optional_json(row.band.wavelength)),
          ("fwhm", optional_json(row.band.fwhm)),
          ("bad_band", Json::boolean(row.band.bad)),
          ("no_data", Json::boolean(row.no_data)),
          (
            "real",
            match row.sample.integer64_decimal() {
              Some(value) => Json::string(value)
              None => finite_json(Some(row.real))
            },
          ),
          ("imaginary", finite_json(row.imaginary)),
          ("calibrated", optional_json(row.calibrated)),
          ("wire_hex", Json::string(row.original_bits)),
        ]),
      ),
    )
  }
  Json::object(
    Map([
      ("x", @json.to_json(self.x)),
      ("y", @json.to_json(self.y)),
      ("units", optional_json(self.units)),
      ("data_type", @json.to_json(self.sample_type.code())),
      (
        "byte_order",
        Json::string(
          if self.byte_order == LittleEndian {
            "little"
          } else {
            "big"
          },
        ),
      ),
      ("spectrum", Json::array(rows)),
    ]),
  )
}
