///|
/// Constraints checked when admitting an image to a data collection.
#derive(Debug)
pub(all) struct AuditPolicy {
  expected_bands : Int32?
  expected_type : SampleType?
  required_fields : ReadOnlyArray[String]
  require_wavelengths : Bool
  require_map_info : Bool
  max_file_bytes : Int64?
}

///|
pub fn AuditPolicy::default() -> AuditPolicy {
  {
    expected_bands: None,
    expected_type: None,
    required_fields: [],
    require_wavelengths: false,
    require_map_info: false,
    max_file_bytes: None,
  }
}

///|
#derive(Debug)
pub struct Diagnostic {
  code : String
  field : String?
  message : String
}

///|
fn[A : ToJson] optional_json(value : A?) -> Json {
  match value {
    Some(value) => @json.to_json(value)
    None => Json::null()
  }
}

///|
pub impl ToJson for Diagnostic with fn to_json(self) {
  Json::object(
    Map([
      ("code", Json::string(self.code)),
      ("field", optional_json(self.field)),
      ("message", Json::string(self.message)),
    ]),
  )
}

///|
#derive(Debug)
pub struct AuditReport {
  header : Header?
  file_bytes : Int64
  expected_bytes : Int64?
  problems : ReadOnlyArray[Diagnostic]
}

///|
pub fn AuditReport::passed(self : AuditReport) -> Bool {
  self.problems.length() == 0
}

///|
fn diagnostic(code : String, field : String?, message : String) -> Diagnostic {
  { code, field, message, }
}

///|
pub fn EnviError::diagnostic(self : EnviError) -> Diagnostic {
  match self {
    InvalidHeader(line, message) =>
      diagnostic("invalid_header", None, "line \{line}: \{message}")
    InvalidField(key, message) =>
      diagnostic("invalid_field", Some(key), message)
    MissingField(key) =>
      diagnostic("missing_field", Some(key), "required field is absent")
    Unsupported(reason) => diagnostic("unsupported", None, reason)
    SizeOverflow =>
      diagnostic(
        "size_overflow",
        None,
        "header implies a file larger than an Int64 byte count",
      )
    PayloadLength(expected, actual) =>
      diagnostic(
        "length_mismatch",
        None,
        "expected \{expected} bytes, got \{actual}",
      )
    OutOfBounds =>
      diagnostic(
        "out_of_bounds",
        None,
        "coordinates or band index outside the raster",
      )
  }
}

///|
fn Header::policy_problems(
  self : Header,
  file_bytes : Int64,
  policy : AuditPolicy,
  problems : Array[Diagnostic],
) -> Unit {
  if policy.expected_bands is Some(count) && count != self.bands {
    problems.push(
      diagnostic(
        "unexpected_band_count",
        Some("bands"),
        "expected \{count}, got \{self.bands}",
      ),
    )
  }
  if policy.expected_type is Some(kind) && kind != self.sample_type {
    problems.push(
      diagnostic(
        "unexpected_type",
        Some("data type"),
        "expected \{kind.code()}, got \{self.sample_type.code()}",
      ),
    )
  }
  if policy.max_file_bytes is Some(limit) && file_bytes > limit {
    problems.push(
      diagnostic(
        "file_budget",
        None,
        "file size \{file_bytes} exceeds \{limit} bytes",
      ),
    )
  }
  let required : Set[String] = Set([])
  for item in policy.required_fields {
    required.insert(clean_text(item).to_lower())
  }
  if policy.require_wavelengths {
    required.insert("wavelength")
    required.insert("wavelength units")
  }
  if policy.require_map_info {
    required.insert("map info")
  }
  let keys = required.to_array()
  keys.sort()
  for key in keys {
    if !core_field(key) && self.lookup(key) is None {
      problems.push(MissingField(key).diagnostic())
    }
  }
}

///|
/// Returns independent size, metadata and collection-policy issues for a file.
pub fn Header::audit(
  self : Header,
  file_bytes : Int64,
  policy~ : AuditPolicy = AuditPolicy::default(),
) -> AuditReport {
  let problems = []
  let expected = Some(self.file_size()) catch {
    error => {
      problems.push(error.diagnostic())
      None
    }
  }
  if expected is Some(count) && file_bytes != count {
    problems.push(PayloadLength(count, file_bytes).diagnostic())
  }
  for entry in self.metadata {
    let (key, value) = entry
    self.validate_metadata_entry(key, value) catch {
      error => problems.push(error.diagnostic())
    }
  }
  self.policy_problems(file_bytes, policy, problems)
  {
    header: Some(self),
    file_bytes,
    expected_bytes: expected,
    problems: ReadOnlyArray::from_array(problems),
  }
}

///|
pub fn audit_pair(
  text : String,
  file_bytes : Int64,
  policy~ : AuditPolicy = AuditPolicy::default(),
) -> AuditReport {
  let header = parse_header(text) catch {
    error =>
      return {
        header: None,
        file_bytes,
        expected_bytes: None,
        problems: [error.diagnostic()],
      }
  }
  header.audit(file_bytes, policy~)
}

///|
pub impl ToJson for AuditReport with fn to_json(self) {
  let header = match self.header {
    Some(h) =>
      Json::object(
        Map([
          ("samples", @json.to_json(h.samples)),
          ("lines", @json.to_json(h.lines)),
          ("bands", @json.to_json(h.bands)),
          ("header_offset", Json::string(h.offset.to_string())),
          ("data_type", @json.to_json(h.sample_type.code())),
          ("interleave", Json::string(h.interleave.name())),
          (
            "byte_order",
            Json::string(
              if h.byte_order == LittleEndian {
                "little"
              } else {
                "big"
              },
            ),
          ),
        ]),
      )
    None => Json::null()
  }
  Json::object(
    Map([
      ("ok", Json::boolean(self.passed())),
      ("header", header),
      ("file_bytes", Json::string(self.file_bytes.to_string())),
      (
        "expected_bytes",
        optional_json(self.expected_bytes.map(value => value.to_string())),
      ),
      (
        "problems",
        Json::array(
          Array::makei(self.problems.length(), i => {
            @json.to_json(self.problems[i])
          }),
        ),
      ),
    ]),
  )
}
