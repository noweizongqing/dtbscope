// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 韦宗庆

// Tree dump: the flat `path` / `property = value` reading.
//
// Distinct from `dts_emit`, which produces source that dtc can compile back.
// This one is a reading aid: every property on its own line under its node
// path, values shown as cells or a quoted string, with no attempt at syntax.
// It lives in the library rather than in each front end because the command
// line and the browser module both need it, and two copies of a formatter
// drift: the first version of the browser copy silently dropped the tail of a
// value that was not a whole number of cells.

///|
/// Renders a whole tree, one line per node and property.
///
/// Node paths start at `/`; properties are indented two spaces under them.
/// Structural warnings the parser tolerated are appended as `# warning:`
/// lines, so a viewer sees them next to the tree rather than not at all.
pub fn dump_tree(tree : Tree) -> String {
  let buf = StringBuilder()
  dump_node(tree.root, "/", buf)
  for w in tree.warnings {
    buf.write_string("# warning: " + w.to_string() + "\n")
  }
  buf.to_string()
}

///|
/// Writes a node and its descendants as `path` lines with indented properties.
fn dump_node(node : Node, path : String, buf : StringBuilder) -> Unit {
  buf.write_string(path + "\n")
  for p in node.properties {
    buf.write_string("  " + p.name + " = " + dump_value(p.value) + "\n")
  }
  for c in node.children {
    let child_path = if path == "/" {
      "/" + c.name
    } else {
      path + "/" + c.name
    }
    dump_node(c, child_path, buf)
  }
}

///|
/// Renders a property value as a cell list or a quoted string.
///
/// The rule for "is this a string" is dtc's: it ends in NUL and everything
/// before the NUL is printable ASCII. Everything else prints as cells, and a
/// tail shorter than a cell prints as hex bytes after them — dropping that tail
/// would hide the last bytes of a value whose length is not a multiple of four,
/// which `compatible = "arm,realview-pb1176", "arm,realview"` is.
fn dump_value(value : Bytes) -> String {
  let n = value.length()
  if n == 0 {
    return "<>"
  }
  // A string list is NUL-separated text with a trailing NUL, which is the shape
  // `compatible = "a,b", "c,d"` encodes to. dtc's rule — one NUL at the end and
  // printable bytes before it — only recognises the single-string case and
  // prints a two-element list as cells, which is technically what the bytes are
  // and useless to read. Splitting on the separators keeps the list readable.
  let parts = text_parts(value)
  if parts is Some(strings) {
    let buf = StringBuilder()
    let mut first = true
    for s in strings {
      if !first {
        buf.write_string(", ")
      }
      first = false
      buf.write_string("\"" + s + "\"")
    }
    return buf.to_string()
  }
  let buf = StringBuilder()
  buf.write_string("<")
  let mut at = 0
  let mut first_cell = true
  while at + 4 <= n {
    // Accumulated in UInt64 so a cell with bit 31 set prints as 0x80000000
    // rather than sign-extending to a value near 2^64.
    let raw = (value.at(at).to_int().to_uint64() << 24) |
      (value.at(at + 1).to_int().to_uint64() << 16) |
      (value.at(at + 2).to_int().to_uint64() << 8) |
      value.at(at + 3).to_int().to_uint64()
    if !first_cell {
      buf.write_string(" ")
    }
    first_cell = false
    buf.write_string(raw.to_string())
    at = at + 4
  }
  if at < n {
    // A tail shorter than a word is a byte string, printed as hex.
    buf.write_string(" bytes:")
    while at < n {
      let b = value.at(at).to_int()
      buf.write_char(hex_digit((b >> 4) & 0xF))
      buf.write_char(hex_digit(b & 0xF))
      at = at + 1
    }
  }
  buf.write_string(">")
  buf.to_string()
}

///|
/// The strings of a NUL-separated text value, or `None` when the bytes are not
/// that.
///
/// Every byte before the final NUL has to be printable ASCII, and there has to
/// be at least one NUL-separated field. An empty value is not text here: it is
/// a boolean property, which prints as `<>` and says something different.
fn text_parts(value : Bytes) -> Array[String]? {
  let n = value.length()
  if n == 0 || value.at(n - 1).to_int() != 0 {
    return None
  }
  let out : Array[String] = []
  let buf = StringBuilder()
  for i in 0..<n {
    let b = value.at(i).to_int()
    if b == 0 {
      out.push(buf.to_string())
      buf.reset()
    } else if b < 0x20 || b > 0x7E {
      return None
    } else {
      buf.write_char(b.unsafe_to_char())
    }
  }
  Some(out)
}

///|
/// One hex digit as a character.
fn hex_digit(n : Int32) -> Char {
  if n < 10 {
    (0x30 + n).unsafe_to_char()
  } else {
    (0x61 + n - 10).unsafe_to_char()
  }
}

///|
/// Every way a query by path can fail.
pub(all) suberror QueryError {
  /// No node has the path that was asked for.
  NoSuchNode(path~ : String)
}

///|
/// Renders a query error.
pub impl Show for QueryError with fn output(self, logger) {
  logger.write_string(
    match self {
      NoSuchNode(path~) => "no node at '\{path}'"
    },
  )
}

///|
/// Exposes the message as a plain method.
pub extend QueryError with Show::{to_string, output}

///|
/// Prints one node and its immediate children, by path.
///
/// The reason this exists next to `dump_tree`: a board file is a few hundred
/// lines and the question is almost always about one node, so `dump | grep -A3
/// serial@1000` is the shape a caller reaches for. Answering it here means the
/// caller does not have to know how far `-A` should reach.
///
/// `path` is a node path such as `/soc/serial@1000`, with `/` for the root. A
/// leading `&` is accepted and looked up in `/__symbols__`, so a label that the
/// base tree exported works as well as the path.
pub fn query_path(tree : Tree, path : String) -> String raise QueryError {
  let target = if path.has_prefix("&") {
    resolve_symbol(tree.root, path[1:].to_owned())
  } else {
    Some(path)
  }
  let found = match target {
    Some(p) => find_node(tree.root, p)
    None => None
  }
  match found {
    None => raise NoSuchNode(path~)
    Some((node, actual)) => {
      let buf = StringBuilder()
      buf.write_string(actual + "\n")
      for p in node.properties {
        buf.write_string("  " + p.name + " = " + dump_value(p.value) + "\n")
      }
      // The children are listed by name rather than expanded: the point of a
      // query is a short answer, and a caller who wants the subtree can ask
      // for one of the paths printed here.
      let mut count = 0
      for c in node.children {
        let child = if actual == "/" {
          "/" + c.name
        } else {
          actual + "/" + c.name
        }
        buf.write_string("  [" + child + "]\n")
        count = count + 1
      }
      if count > 0 {
        buf.write_string("  (\{count} child node(s))\n")
      }
      buf.to_string()
    }
  }
}

///|
/// Looks a label up in `/__symbols__`, the table dtc writes under `-@`.
///
/// Returns the path the label names, or `None` when the tree was built without
/// symbols and has no table at all.
fn resolve_symbol(root : Node, label : String) -> String? {
  for c in root.children {
    if c.name == "__symbols__" {
      for p in c.properties {
        if p.name == label {
          let bytes = p.value
          if bytes.length() > 0 && bytes.at(bytes.length() - 1).to_int() == 0 {
            let buf = StringBuilder()
            for i in 0..<(bytes.length() - 1) {
              buf.write_char(bytes.at(i).to_int().unsafe_to_char())
            }
            return Some(buf.to_string())
          }
        }
      }
    }
  }
  None
}

///|
/// Finds a node by path, returning it with the path it was actually found at.
///
/// The second half of the pair matters when a caller passed a label: the
/// resolved path is what the header line should print, not the label.
fn find_node(root : Node, path : String) -> (Node, String)? {
  if path == "/" || path == "" {
    return Some((root, "/"))
  }
  let parts : Array[String] = []
  for part in split_on(path, '/') {
    if part.length() > 0 {
      parts.push(part)
    }
  }
  let mut node = root
  let mut at = "/"
  for part in parts {
    let mut next : Node? = None
    for c in node.children {
      if c.name == part {
        next = Some(c)
      }
    }
    match next {
      Some(child) => {
        node = child
        at = if at == "/" { "/" + part } else { at + "/" + part }
      }
      None => return None
    }
  }
  Some((node, at))
}

///|
/// Splits a string on one character, keeping empty fields.
///
/// `String::split` is not on the surface this module builds against, and the
/// caller filters the empties anyway, so the local version is enough.
fn split_on(text : String, sep : Char) -> Array[String] {
  let out : Array[String] = []
  let mut start = 0
  for i in 0..<text.length() {
    if text.get_char(i).unwrap() == sep {
      out.push(text[start:i].to_owned())
      start = i + 1
    }
  }
  out.push(text[start:].to_owned())
  out
}
