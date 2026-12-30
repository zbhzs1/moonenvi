///|
pub fn Header::lookup(self : Header, key : String) -> String? {
  let key = clean_text(key).to_lower()
  for entry in self.metadata {
    let (name, value) = entry
    if key == name {
      return Some(value)
    }
  }
  None
}

///|
fn list_item(chars : ArrayView[Char], key : String) -> String raise EnviError {
  let item = clean_text(String::from_array(chars))
  if item == "" {
    raise InvalidField(key, "empty list item")
  }
  item
}

///|
fn list_value(key : String, value : String) -> Array[String] raise EnviError {
  let chars = clean_text(value).to_array()
  let end = chars.length() - 1
  if end < 1 || chars[0] != '{' || chars[end] != '}' {
    raise InvalidField(key, "expected a braced list")
  }
  let items = []
  let mut start = 1
  let mut nested = 0
  for i in 1..<end {
    match chars[i] {
      '{' => nested += 1
      '}' => {
        nested -= 1
        if nested < 0 {
          raise InvalidField(key, "unbalanced braces in list")
        }
      }
      ',' if nested == 0 => {
        items.push(list_item(chars[start:i], key))
        start = i + 1
      }
      _ => ()
    }
  }
  if nested != 0 {
    raise InvalidField(key, "unbalanced braces in list")
  }
  items.push(list_item(chars[start:end], key))
  items
}

///|
fn encode_list(items : ArrayView[String]) -> String {
  let out = StringBuilder()
  out.write_string("{")
  for index, item in items {
    if index > 0 {
      out.write_string(", ")
    }
    out.write_string(item)
  }
  out.write_string("}")
  out.to_string()
}

///|
fn number(key : String, value : String) -> Double raise EnviError {
  @string.parse_double(value) catch {
    _ => raise InvalidField(key, "invalid number: " + value)
  }
}

///|
fn finite_number(key : String, value : String) -> Double raise EnviError {
  let n = number(key, value)
  if !n.is_finite() {
    raise InvalidField(key, "non-finite number: " + value)
  }
  n
}

///|
fn band_field(key : String) -> Bool {
  match key {
    "band names"
    | "wavelength"
    | "fwhm"
    | "bbl"
    | "data gain values"
    | "data offset values"
    | "data reflectance gain values"
    | "data reflectance offset values"
    | "solar irradiance" => true
    _ => false
  }
}

///|
fn band_entries(
  header : Header,
  key : String,
  value : String,
) -> Array[String] raise EnviError {
  let items = list_value(key, value)
  if items.length() != header.bands {
    raise InvalidField(
      key,
      "expected \{header.bands} values, got \{items.length()}",
    )
  }
  for item in items {
    match key {
      "band names" => ()
      "bbl" =>
        if item != "0" && item != "1" {
          raise InvalidField(key, "bad-band flag must be 0 or 1")
        }
      "fwhm" =>
        if finite_number(key, item) < 0.0 {
          raise InvalidField(key, "band width must be nonnegative")
        }
      _ => ignore(finite_number(key, item))
    }
  }
  items
}

///|
fn default_bands(
  header : Header,
  value : String,
) -> Array[Int32] raise EnviError {
  let items = list_value("default bands", value)
  if items.length() != 1 && items.length() != 3 {
    raise InvalidField("default bands", "expected one or three display bands")
  }
  items.map(item => {
    let n = decimal("default bands", item)
    if n < 1L || n > header.bands.to_int64() {
      raise InvalidField(
        "default bands",
        "band outside the source image: " + item,
      )
    }
    n.to_int() - 1
  })
}

///|
#derive(Debug)
pub struct MapReference {
  projection : String
  sample : Double
  line : Double
  east : Double
  north : Double
  pixel_width : Double
  pixel_height : Double
  priv tail : ReadOnlyArray[String]
}

///|
fn map_reference(value : String) -> MapReference raise EnviError {
  let key = "map info"
  let items = list_value(key, value)
  if items.length() < 7 {
    raise InvalidField(
      key, "expected projection, tie point and two pixel sizes",
    )
  }
  let sample = finite_number(key, items[1])
  let line = finite_number(key, items[2])
  let east = finite_number(key, items[3])
  let north = finite_number(key, items[4])
  let pixel_width = finite_number(key, items[5])
  let pixel_height = finite_number(key, items[6])
  if pixel_width <= 0.0 || pixel_height <= 0.0 {
    raise InvalidField(key, "pixel sizes must be positive")
  }
  {
    projection: items[0],
    sample,
    line,
    east,
    north,
    pixel_width,
    pixel_height,
    tail: ReadOnlyArray::from_array(items[7:].to_owned()),
  }
}

///|
pub fn Header::map_reference(self : Header) -> MapReference? raise EnviError {
  match self.lookup("map info") {
    Some(value) => Some(map_reference(value))
    None => None
  }
}

///|
fn map_rotation(reference : MapReference) -> Double raise EnviError {
  let mut rotation = None
  for item in reference.tail {
    let parts = item.split("=").to_array()
    if parts.length() > 1 &&
      clean_text(parts[0].to_owned()).to_lower() == "rotation" {
      if rotation is Some(_) || parts.length() != 2 {
        raise InvalidField("map info", "invalid or duplicate rotation")
      }
      rotation = Some(
        finite_number("map info", clean_text(parts[1].to_owned())),
      )
    }
  }
  rotation.unwrap_or(0.0)
}

///|
fn crop_map(
  reference : MapReference,
  window : Window,
) -> String raise EnviError {
  if map_rotation(reference) != 0.0 {
    raise Unsupported("cropping rotated map info")
  }
  let origin = reference.project({
    x: window.x.to_double(),
    y: window.y.to_double(),
  })
  let items = [
    reference.projection,
    "1",
    "1",
    "\{origin.east}",
    "\{origin.north}",
    "\{reference.pixel_width}",
    "\{reference.pixel_height}",
  ]
  for item in reference.tail {
    items.push(item)
  }
  encode_list(items[:])
}

///|
/// Checks recognized spectral, display and map fields without modifying them.
pub fn Header::validate_metadata(self : Header) -> Unit raise EnviError {
  for entry in self.metadata {
    let (key, value) = entry
    self.validate_metadata_entry(key, value)
  }
}

///|
fn Header::validate_metadata_entry(
  self : Header,
  key : String,
  value : String,
) -> Unit raise EnviError {
  if band_field(key) {
    ignore(band_entries(self, key, value))
    return
  }
  match key {
    "default bands" => ignore(default_bands(self, value))
    "map info" => ignore(map_rotation(map_reference(value)))
    "data ignore value" => ignore(self.parse_ignore_marker(value))
    "x start" | "y start" => ignore(image_start(key, value))
    "reflectance scale factor" =>
      if finite_number(key, value) <= 0.0 {
        raise InvalidField(key, "scale factor must be positive")
      }
    "wavelength units" =>
      if clean_text(value) == "" {
        raise InvalidField(key, "expected a unit name")
      }
    _ => ()
  }
}

///|
fn image_start(key : String, value : String) -> Int64 raise EnviError {
  @string.parse_int64(value) catch {
    _ => raise InvalidField(key, "expected an image coordinate")
  }
}

///|
fn crop_image_start(
  key : String,
  value : String,
  offset : Int32,
) -> String raise EnviError {
  let start = image_start(key, value)
  if start > 9223372036854775807L - offset.to_int64() {
    raise InvalidField(key, "cropped image coordinate exceeds Int64")
  }
  (start + offset.to_int64()).to_string()
}

///|
fn Header::remap_display(
  self : Header,
  selected : ReadOnlyArray[Int32],
  value : String,
) -> String? raise EnviError {
  let display = default_bands(self, value)
  let indices : Map[Int32, Int32] = Map([])
  for i in 0..<selected.length() {
    indices[selected[i]] = i + 1
  }
  let updated = []
  for band in display {
    match indices.get(band) {
      Some(index) => updated.push("\{index}")
      None => return None
    }
  }
  Some(encode_list(updated[:]))
}

///|
/// Returns the header that describes the bytes produced by this window plan.
pub fn WindowPlan::output_header(self : WindowPlan) -> Header raise EnviError {
  self.source.crop_header(self.window, self.selected)
}

///|
fn Header::crop_header(
  source : Header,
  window : Window,
  selected : ReadOnlyArray[Int32],
) -> Header raise EnviError {
  source.validate_metadata()
  let metadata = []
  let spatial_change = window != source.whole_window()
  let band_count = selected.length()
  let mut band_change = band_count != source.bands
  for i in 0..<band_count {
    if selected[i] != i {
      band_change = true
    }
  }
  for entry in source.metadata {
    let (key, value) = entry
    if spatial_change &&
      (key.contains("rpc") || key.contains("rsm") || key == "geo points") {
      raise Unsupported("updating spatial metadata: " + key)
    }
    if band_change && band_field(key) {
      let items = band_entries(source, key, value)
      let selection = Array::makei(band_count, i => items[selected[i]])
      metadata.push((key, encode_list(selection[:])))
    } else if band_change && key == "default bands" {
      if source.remap_display(selected, value) is Some(updated) {
        metadata.push((key, updated))
      }
    } else if spatial_change && key == "map info" {
      metadata.push((key, crop_map(map_reference(value), window)))
    } else if spatial_change && (key == "x start" || key == "y start") {
      let offset = if key == "x start" { window.x } else { window.y }
      metadata.push((key, crop_image_start(key, value, offset)))
    } else {
      metadata.push(entry)
    }
  }
  // ENVI treats missing parent-image coordinates as zero.
  if window.x != 0 && source.lookup("x start") is None {
    metadata.push(("x start", window.x.to_string()))
  }
  if window.y != 0 && source.lookup("y start") is None {
    metadata.push(("y start", window.y.to_string()))
  }
  {
    ..source,
    samples: window.width,
    lines: window.height,
    bands: band_count,
    offset: 0L,
    interleave: Bsq,
    metadata: ReadOnlyArray::from_array(metadata),
  }
}

///|
pub fn WindowPlan::crop(
  self : WindowPlan,
  read : (Int64, Int32) -> Bytes raise,
) -> Raster raise {
  let header = self.output_header()
  { header, bytes: self.read(read), }
}
