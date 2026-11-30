// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 韦宗庆

// WebAssembly entry points.
//
// A browser caller cannot pass MoonBit's own `Bytes` or `String` across the
// boundary directly, so each entry point here takes and returns the types
// JavaScript can hand over: byte arrays in, a UTF-8 byte array out. The
// caller allocates the input in this module's heap and reads the result back
// out of it.

///|
/// Renders a blob as a tree, or returns a message prefixed with `!`.
///
/// The prefix rather than a separate status channel keeps the boundary to one
/// function per operation: the caller checks the first byte rather than
/// coordinating two calls and a shared error slot.
pub fn dump_blob(blob : Bytes) -> Bytes {
  let text = @lib.dump_tree(@lib.parse_tree(blob)) catch {
    e => "!" + e.to_string()
  }
  @utf8.encode(text)
}

///|
/// Compiles DTS source to a blob, or returns a message prefixed with `!`.
///
/// `symbols` is dtc's `-@`: export every label into `/__symbols__` so an
/// overlay written later can name these nodes by label. It is a flag rather
/// than always on because the node changes the bytes, and a blob built without
/// it has to stay identical to what `dtc` produces without `-@`.
pub fn compile_source(source : Bytes, symbols : Bool) -> Bytes {
  let out = try {
    let text = @utf8.decode(source)
    let file = @lib.parse_source(text)
    let resolved = if symbols {
      @lib.export_symbols(file)
    } else {
      @lib.resolve_references(file)
    }
    @lib.encode_blob(resolved)
  } catch {
    e => return @utf8.encode("!" + e.to_string())
  }
  out
}

///|
/// Renders a blob as device tree source, the way `dtc -I dtb -O dts` would.
///
/// Separate from `dump_blob` because the two answer different questions: the
/// dump is a reading aid with every property flattened, while this produces
/// text that `dtc` can compile back.
pub fn decompile_blob(blob : Bytes) -> Bytes {
  let text = @lib.emit_source(@lib.parse_tree(blob)) catch {
    e => "!" + e.to_string()
  }
  @utf8.encode(text)
}

///|
/// Runs the structural checks and returns the rendered findings.
///
/// Returns an empty byte array when there is nothing to report, so the caller
/// can treat "no output" as "clean" the same way the CLI does. A `.dtbo` is
/// checked in overlay mode, which the caller selects because the page knows
/// which file it handed over.
pub fn check_blob(blob : Bytes, is_overlay : Bool) -> Bytes {
  let text = try {
    let report = @lib.check_tree(@lib.parse_tree(blob), is_overlay)
    let rendered = report.render()
    let summary = "\{report.count(Error)} error(s), \{report.count(Warning)} warning(s)\n"
    rendered + summary
  } catch {
    e => return @utf8.encode("!" + e.to_string())
  }
  @utf8.encode(text)
}

///|
/// Returns one node's properties, or a message prefixed with `!`.
pub fn query_blob(blob : Bytes, path : Bytes) -> Bytes {
  let text = @lib.query_path(@lib.parse_tree(blob), @utf8.decode(path)) catch {
    e => return @utf8.encode("!" + e.to_string())
  }
  @utf8.encode(text)
}
