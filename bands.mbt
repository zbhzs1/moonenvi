///|
#derive(Debug)
pub struct BandDescriptor {
  index : Int32
  name : String?
  wavelength : Double?
  fwhm : Double?
  bad : Bool
  gain : Double?
  offset : Double?
}

///|
#derive(Debug)
pub struct BandCatalog {
  units : String?
  entries : ReadOnlyArray[BandDescriptor]
}

///|
fn Header::band_strings(
  self : Header,
  key : String,
) -> Array[String]? raise EnviError {
  match self.lookup(key) {
    Some(value) => Some(band_entries(self, key, value))
    None => None
  }
}

///|
fn Header::band_numbers(
  self : Header,
  key : String,
) -> Array[Double]? raise EnviError {
  match self.band_strings(key) {
    Some(items) => Some(items.map(item => finite_number(key, item)))
    None => None
  }
}

///|
/// Parses and checks per-band fields once for downstream selection and export.
pub fn Header::band_catalog(
  self : Header,
  max_bands~ : Int32 = 100000,
) -> BandCatalog raise EnviError {
  if self.bands > max_bands {
    raise InvalidField("bands", "band count exceeds the catalog limit")
  }
  let units = self.lookup("wavelength units")
  if units == Some("") {
    raise InvalidField("wavelength units", "expected a unit name")
  }
  let names = self.band_strings("band names")
  let wavelengths = self.band_numbers("wavelength")
  let widths = self.band_numbers("fwhm")
  let flags = self.band_strings("bbl")
  let gains = self.band_numbers("data gain values")
  let offsets = self.band_numbers("data offset values")
  let entries = Array::makei(self.bands, index => {
    index,
    name: names.map(v => v[index]),
    wavelength: wavelengths.map(v => v[index]),
    fwhm: widths.map(v => v[index]),
    bad: flags.map(v => v[index] == "0").unwrap_or(false),
    gain: gains.map(v => v[index]),
    offset: offsets.map(v => v[index]),
  })
  { units, entries: ReadOnlyArray::from_array(entries), }
}

///|
#derive(Debug)
pub(all) enum WavelengthUnit {
  Nanometers
  Micrometers
  Meters
  Wavenumber
}

///|
pub fn parse_wavelength_unit(value : String) -> WavelengthUnit raise EnviError {
  match clean_text(value).to_lower() {
    "nm" | "nanometers" | "nanometres" => Nanometers
    "um" | "microns" | "micrometers" | "micrometres" => Micrometers
    "m" | "meters" | "metres" => Meters
    "cm-1" | "cm^-1" | "wavenumber" | "wavenumbers" => Wavenumber
    _ => raise Unsupported("wavelength unit " + value)
  }
}

///|
pub fn WavelengthUnit::nanometers(
  self : WavelengthUnit,
  value : Double,
) -> Double raise EnviError {
  if !value.is_finite() || value <= 0.0 {
    raise InvalidField(
      "wavelength", "a positive finite coordinate is required for unit conversion",
    )
  }
  let nm = match self {
    Nanometers => value
    Micrometers => value * 1000.0
    Meters => value * 1.0e9
    Wavenumber => 1.0e7 / value
  }
  if !nm.is_finite() || nm <= 0.0 {
    raise InvalidField("wavelength", "converted coordinate out of range")
  }
  nm
}

///|
fn BandCatalog::wavelength_unit(
  self : BandCatalog,
) -> WavelengthUnit raise EnviError {
  guard self.units is Some(units) else {
    raise MissingField("wavelength units")
  }
  parse_wavelength_unit(units)
}

///|
/// Finds the nearest usable band. Equal distances retain source order.
pub fn BandCatalog::nearest(
  self : BandCatalog,
  value : Double,
  unit : WavelengthUnit,
  include_bad~ : Bool = false,
) -> BandDescriptor? raise EnviError {
  let reference = self.wavelength_unit()
  let target = unit.nanometers(value)
  let mut result = None
  let mut best = 0.0
  for band in self.entries {
    if band.bad && !include_bad {
      continue
    }
    if band.wavelength is Some(wavelength) {
      let delta = (reference.nanometers(wavelength) - target).abs()
      if result is None || delta < best {
        best = delta
        result = Some(band)
      }
    }
  }
  result
}

///|
/// Selects a closed wavelength interval and retains source band order.
pub fn BandCatalog::between(
  self : BandCatalog,
  lower : Double,
  upper : Double,
  unit : WavelengthUnit,
  include_bad~ : Bool = false,
) -> Array[Int32] raise EnviError {
  if lower > upper {
    raise InvalidField("wavelength", "lower bound exceeds upper bound")
  }
  let reference = self.wavelength_unit()
  let a = unit.nanometers(lower)
  let b = unit.nanometers(upper)
  let lo = @cmp.minimum(a, b)
  let hi = @cmp.maximum(a, b)
  let result = []
  for band in self.entries {
    if band.bad && !include_bad {
      continue
    }
    if band.wavelength is Some(wavelength) {
      let center = reference.nanometers(wavelength)
      if center >= lo && center <= hi {
        result.push(band.index)
      }
    }
  }
  result
}

///|
pub impl ToJson for BandCatalog with fn to_json(self) {
  let bands = []
  for band in self.entries {
    bands.push(
      Json::object(
        Map([
          ("index", @json.to_json(band.index)),
          ("name", optional_json(band.name)),
          ("wavelength", optional_json(band.wavelength)),
          ("fwhm", optional_json(band.fwhm)),
          ("bad_band", Json::boolean(band.bad)),
          ("gain", optional_json(band.gain)),
          ("offset", optional_json(band.offset)),
        ]),
      ),
    )
  }
  Json::object(
    Map([("units", optional_json(self.units)), ("bands", Json::array(bands))]),
  )
}
