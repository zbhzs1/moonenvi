///|
pub struct AuditEntry {
  id : String
  header_path : String
  payload_path : String
  policy : AuditPolicy
}

///|
pub struct AuditManifest {
  entries : ReadOnlyArray[AuditEntry]
}

///|
fn json_object(
  value : Json,
  path : String,
) -> Map[String, Json] raise EnviError {
  match value {
    Object(items) => items
    _ => raise InvalidField(path, "expected an object")
  }
}

///|
fn json_text(value : Json, path : String) -> String raise EnviError {
  match value {
    String(text) if clean_text(text) != "" => text
    _ => raise InvalidField(path, "expected a non-empty string")
  }
}

///|
fn json_required(
  fields : Map[String, Json],
  key : String,
  path : String,
) -> Json raise EnviError {
  match fields.get(key) {
    Some(value) => value
    None => raise MissingField(path + "." + key)
  }
}

///|
fn json_bool(value : Json, path : String) -> Bool raise EnviError {
  match value {
    True => true
    False => false
    _ => raise InvalidField(path, "expected a boolean")
  }
}

///|
fn json_positive(value : Json, path : String) -> Int32 raise EnviError {
  match value {
    Number(n, ..) if n >= 1.0 && n <= 2147483647.0 && n == n.floor() =>
      n.to_int()
    _ => raise InvalidField(path, "expected a positive Int32 integer")
  }
}

///|
fn path_segment(value : String) -> Bool {
  value != "" &&
  value != "." &&
  value != ".." &&
  !value.contains("\\") &&
  !value.contains(":") &&
  !value.contains("\u0000") &&
  !value.has_suffix(".") &&
  !value.has_suffix(" ") &&
  value == clean_text(value)
}

///|
fn manifest_path(value : Json, path : String) -> String raise EnviError {
  let text = json_text(value, path)
  for part in text.split("/") {
    if !path_segment(part.to_owned()) {
      raise InvalidField(
        path, "expected a relative path with slash-delimited components",
      )
    }
  }
  text
}

///|
fn required_fields_json(
  value : Json,
  path : String,
) -> ReadOnlyArray[String] raise EnviError {
  guard value is Array(items) else {
    raise InvalidField(path, "expected an array of field names")
  }
  let seen : Set[String] = Set([])
  let result = []
  for item in items {
    let name = clean_text(json_text(item, path)).to_lower()
    if seen.contains(name) {
      raise InvalidField(path, "duplicate field name: " + name)
    }
    seen.insert(name)
    result.push(name)
  }
  ReadOnlyArray::from_array(result)
}

///|
fn apply_audit_policy(
  base : AuditPolicy,
  value : Json,
  path : String,
) -> AuditPolicy raise EnviError {
  let fields = json_object(value, path)
  let mut result = base
  for key, field in fields {
    let location = path + "." + key
    match key {
      "expected_bands" =>
        result = {
          ..result,
          expected_bands: Some(json_positive(field, location)),
        }
      "expected_type" => {
        let code = json_positive(field, location)
        result = {
          ..result,
          expected_type: Some(parse_sample_type(code.to_string())),
        }
      }
      "required_fields" =>
        result = {
          ..result,
          required_fields: required_fields_json(field, location),
        }
      "require_wavelengths" =>
        result = { ..result, require_wavelengths: json_bool(field, location), }
      "require_map_info" =>
        result = { ..result, require_map_info: json_bool(field, location), }
      "max_file_bytes" => {
        let size = decimal(location, json_text(field, location))
        if size < 1L {
          raise InvalidField(location, "expected a positive decimal byte count")
        }
        result = { ..result, max_file_bytes: Some(size), }
      }
      _ => raise InvalidField(location, "unknown policy key")
    }
  }
  result
}

///|
fn check_json_fields(
  fields : Map[String, Json],
  allowed : ArrayView[String],
  path : String,
) -> Unit raise EnviError {
  for key, _ in fields {
    let mut found = false
    for name in allowed {
      if name == key {
        found = true
        break
      }
    }
    if !found {
      raise InvalidField(path + "." + key, "unknown field")
    }
  }
}

///|
fn parse_entry(
  value : Json,
  common : AuditPolicy,
  index : Int32,
) -> AuditEntry raise EnviError {
  let path = "pairs[\{index}]"
  let fields = json_object(value, path)
  check_json_fields(fields, ["id", "header", "payload", "policy"][:], path)
  let id = json_text(json_required(fields, "id", path), path + ".id")
  let header_path = manifest_path(
    json_required(fields, "header", path),
    path + ".header",
  )
  let payload_path = manifest_path(
    json_required(fields, "payload", path),
    path + ".payload",
  )
  let policy = match fields.get("policy") {
    Some(value) => apply_audit_policy(common, value, path + ".policy")
    None => common
  }
  { id, header_path, payload_path, policy, }
}

///|
pub fn parse_audit_manifest(
  text : String,
  max_entries~ : Int32 = 10000,
) -> AuditManifest raise EnviError {
  let document = @json.parse(text, reject_duplicate_keys=true) catch {
    error => raise InvalidField("manifest", error.to_string())
  }
  let fields = json_object(document, "manifest")
  check_json_fields(fields, ["version", "policy", "pairs"][:], "manifest")
  let version = json_positive(
    json_required(fields, "version", "manifest"),
    "version",
  )
  if version != 1 {
    raise InvalidField("version", "expected manifest schema version 1")
  }
  let base = AuditPolicy::default()
  let policy = match fields.get("policy") {
    Some(value) => apply_audit_policy(base, value, "policy")
    None => base
  }
  guard json_required(fields, "pairs", "manifest") is Array(items) else {
    raise InvalidField("pairs", "expected an array of ENVI file pairs")
  }
  if items.length() == 0 || items.length() > max_entries {
    raise InvalidField("pairs", "expected between 1 and \{max_entries} entries")
  }
  let seen : Set[String] = Set([])
  let entries = []
  for index, item in items {
    let entry = parse_entry(item, policy, index)
    if seen.contains(entry.id) {
      raise InvalidField("id", "duplicate pair id: " + entry.id)
    }
    seen.insert(entry.id)
    entries.push(entry)
  }
  { entries: ReadOnlyArray::from_array(entries), }
}

///|
pub struct AuditItem {
  id : String
  report : AuditReport?
  io_problem : String?
}

///|
pub impl ToJson for AuditItem with fn to_json(self) {
  Json::object(
    Map([
      ("id", Json::string(self.id)),
      ("report", optional_json(self.report)),
      ("io_problem", optional_json(self.io_problem)),
    ]),
  )
}

///|
#derive(ToJson)
pub struct BatchAudit {
  passed : Int32
  failed : Int32
  pairs : Array[AuditItem]
}

///|
/// Executes each manifest entry independently and keeps the supplied order.
pub fn AuditManifest::run(
  self : AuditManifest,
  read_header : (String) -> String raise,
  payload_size : (String) -> Int64 raise,
  describe_error : (Error) -> String,
) -> BatchAudit {
  let pairs = []
  let mut passed = 0
  for entry in self.entries {
    try {
      let header = read_header(entry.header_path)
      let length = payload_size(entry.payload_path)
      let report = audit_pair(header, length, policy=entry.policy)
      if report.passed() {
        passed += 1
      }
      pairs.push({ id: entry.id, report: Some(report), io_problem: None, })
    } catch {
      error =>
        pairs.push({
          id: entry.id,
          report: None,
          io_problem: Some(describe_error(error)),
        })
    }
  }
  { passed, failed: pairs.length() - passed, pairs, }
}
