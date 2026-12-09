///|
#derive(Debug)
pub(all) struct ScanOptions {
  quality : QualityOptions
  include_bad : Bool
  max_bands : Int32
}

///|
pub fn ScanOptions::default() -> ScanOptions {
  { quality: QualityOptions::default(), include_bad: true, max_bands: 10000, }
}

///|
#derive(Debug)
pub struct WindowQuality {
  window : Window
  read_requests : Int64
  skipped_bad : Int32
  total_samples : Int64
  valid_samples : Int64
  no_data_samples : Int64
  nan_samples : Int64
  infinite_samples : Int64
  bands : ReadOnlyArray[BandQuality]
}

///|
/// Inspects all eligible bands and applies one read-count budget to the scan.
/// The report covers the requested source window, with source coordinates for extrema.
pub fn Header::scan_quality(
  self : Header,
  window : Window,
  read : (Int64, Int32) -> Bytes raise,
  options~ : ScanOptions = ScanOptions::default(),
) -> WindowQuality raise {
  self.check_window(window)
  let quality = options.quality
  if !self.is_complex() && quality.component != Real {
    raise InvalidField("component", "a complex sample type is required")
  }
  let plan = self.quality_plan(window, quality)
  let catalog = self.band_catalog(max_bands=options.max_bands)
  let eligible = []
  for band in catalog.entries {
    if options.include_bad || !band.bad {
      eligible.push(band)
    }
  }
  let read_requests = mul_size(eligible.length().to_int64(), plan.requests)
  if read_requests > quality.max_reads.to_int64() {
    raise InvalidField(
      "quality limits", "window scan exceeds the total read count",
    )
  }
  let marker = self.ignore_marker(quality.respect_ignore_value)
  let mut valid_samples = 0L
  let mut no_data_samples = 0L
  let mut nan_samples = 0L
  let mut infinite_samples = 0L
  let bands = []
  for band in eligible {
    let result = self.scan_band(
      window,
      read,
      quality.component,
      plan,
      marker,
      band,
    )
    valid_samples += result.valid
    no_data_samples += result.no_data
    nan_samples += result.nan
    infinite_samples += result.infinite
    bands.push(result)
  }
  {
    window,
    read_requests,
    skipped_bad: self.bands - eligible.length(),
    total_samples: mul_size(
      window.width.to_int64() * window.height.to_int64(),
      eligible.length().to_int64(),
    ),
    valid_samples,
    no_data_samples,
    nan_samples,
    infinite_samples,
    bands: ReadOnlyArray::from_array(bands),
  }
}
