// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 韦宗庆

// Parser tests.
//
// Sources here are small hand-written cases that each isolate one rule.
// `internal/fixtures/*.dts` are used as the realistic inputs; they are the same
// files dtc compiles, so a parse that succeeds on them is a parse that agrees
// with the format on real content.

///|
/// Parses and returns the root node, failing the test on an error.
fn root_of(source : String) -> SourceNode raise {
  let file = parse_source(source)
  file.root
}

///|
/// Finds a child node by name.
fn child_node(node : SourceNode, name : String) -> SourceNode raise {
  for c in node.children {
    if c.name == name {
      return c
    }
  }
  raise Failure("no child named \{name}")
}

///|
/// Finds a property by name.
fn find_prop(node : SourceNode, name : String) -> SourceProperty raise {
  for p in node.properties {
    if p.name == name {
      return p
    }
  }
  raise Failure("no property \{name}")
}

///|
/// Renders a value part as text so that assertions stay readable.
fn show_part(part : ValuePart) -> String {
  match part {
    Text(s) => "\"" + s + "\""
    Cells(cs) => "<" + join_nums(cs) + ">"
    Bytes(bs) => "[" + join_bytes(bs) + "]"
    Ref(l) => "&" + l
    PathRef(p) => "&{" + p + "}"
    PathString(l) => l
    Refs(inner) => {
      // Rendered as `<` and `>` around the pieces so that a mixed cell list
      // reads the same as a plain one in an assertion.
      let pieces : Array[String] = []
      for p in inner {
        pieces.push(show_part(p))
      }
      "<" + join_with(pieces, " ") + ">"
    }
    TypedCells(w, cs) => "/bits/ " + w.to_string() + " <" + join_nums(cs) + ">"
  }
}

///|
/// Joins numbers with spaces.
fn join_nums(values : Array[UInt64]) -> String {
  let buf = StringBuilder()
  let mut first = true
  for v in values {
    if !first {
      buf.write_string(" ")
    }
    first = false
    buf.write_string(v.to_string())
  }
  buf.to_string()
}

///|
/// Joins bytes as two hex digits each.
fn join_bytes(values : Array[Byte]) -> String {
  let digits = "0123456789abcdef"
  let buf = StringBuilder()
  let mut first = true
  for b in values {
    if !first {
      buf.write_string(" ")
    }
    first = false
    let n = b.to_int()
    buf.write_char(digits.get_char((n >> 4) & 0xF).unwrap())
    buf.write_char(digits.get_char(n & 0xF).unwrap())
  }
  buf.to_string()
}

///|
/// Renders a whole value as comma-separated parts.
fn show_value(v : Value) -> String {
  let parts : Array[String] = []
  for p in v.parts {
    parts.push(show_part(p))
  }
  join_with(parts, ", ")
}

///|
/// Joins strings with a separator.
fn join_with(values : Array[String], sep : String) -> String {
  let buf = StringBuilder()
  let mut first = true
  for v in values {
    if !first {
      buf.write_string(sep)
    }
    first = false
    buf.write_string(v)
  }
  buf.to_string()
}

///|
/// The smallest legal file: a version directive and an empty root node.
test "empty root node" {
  let root = root_of("/dts-v1/; / { };")
  inspect(root.name, content="")
  inspect(root.properties.length(), content="0")
  inspect(root.children.length(), content="0")
}

///|
/// Strings, cells and booleans on a root node.
test "property value forms" {
  let src =
    #|/dts-v1/;
    #|/ {
    #|  model = "test board";
    #|  #address-cells = <1>;
    #|  #size-cells = <2>;
    #|  interrupt-controller;
    #|  two = "a", "b";
    #|};
  let root = root_of(src)
  inspect(show_value(find_prop(root, "model").value), content="\"test board\"")
  inspect(show_value(find_prop(root, "#address-cells").value), content="<1>")
  inspect(show_value(find_prop(root, "#size-cells").value), content="<2>")
  inspect(show_value(find_prop(root, "interrupt-controller").value), content="")
  inspect(show_value(find_prop(root, "two").value), content="\"a\", \"b\"")
}

///|
/// A child node carrying a unit address and its own properties.
test "child node with unit address" {
  let src =
    #|/dts-v1/;
    #|/ {
    #|  soc {
    #|    serial@10000000 {
    #|      reg = <0x10000000 0x100>;
    #|      status = "okay";
    #|    };
    #|  };
    #|};
  let root = root_of(src)
  let soc = child_node(root, "soc")
  let serial = child_node(soc, "serial@10000000")
  inspect(show_value(find_prop(serial, "reg").value), content="<268435456 256>")
  inspect(show_value(find_prop(serial, "status").value), content="\"okay\"")
}

///|
/// A label before a node, then a reference to it from another node.
test "labels and references" {
  let src =
    #|/dts-v1/;
    #|/ {
    #|  intc: interrupt-controller@1000 {
    #|    interrupt-controller;
    #|    #interrupt-cells = <2>;
    #|  };
    #|  serial@2000 {
    #|    interrupt-parent = <&intc>;
    #|  };
    #|};
  let root = root_of(src)
  let intc = child_node(root, "interrupt-controller@1000")
  inspect(intc.labels.length(), content="1")
  inspect(intc.labels[0], content="intc")
  let serial = child_node(root, "serial@2000")
  inspect(
    show_value(find_prop(serial, "interrupt-parent").value),
    content="<<> &intc <>>",
  )
}

///|
/// A reference in the middle of a cell list, which is how `phandle`-taking
/// properties such as `clocks` are usually written.
test "reference between cells" {
  let src =
    #|/dts-v1/;
    #|/ {
    #|  clk: clock { };
    #|  dev {
    #|    clocks = <1 &clk 2>;
    #|  };
    #|};
  let root = root_of(src)
  let dev = child_node(root, "dev")
  // The reference splits the cell list, so the value comes back as one part
  // holding the pieces in order.
  let v = find_prop(dev, "clocks").value
  inspect(v.parts.length(), content="1")
  match v.parts[0] {
    Refs(inner) => inspect(inner.length(), content="3")
    _ => raise Failure("expected a Refs part")
  }
}

///|
/// A path reference, written `&{/path}` rather than through a label.
test "path reference" {
  let src =
    #|/dts-v1/;
    #|/ {
    #|  dev {
    #|    parent = <&{/soc/bus}>;
    #|  };
    #|  soc { bus { }; };
    #|};
  let root = root_of(src)
  let dev = child_node(root, "dev")
  inspect(
    show_value(find_prop(dev, "parent").value),
    content="<<> &{/soc/bus} <>>",
  )
}

///|
/// A byte string.
test "byte string" {
  let src =
    #|/dts-v1/;
    #|/ {
    #|  mac-address = [00 11 22 aa bb cc];
    #|};
  let root = root_of(src)
  inspect(
    show_value(find_prop(root, "mac-address").value),
    content="[00 11 22 aa bb cc]",
  )
}

///|
/// `/bits/ 8` narrows the cells to bytes.
test "bits directive" {
  let src =
    #|/dts-v1/;
    #|/ {
    #|  code = /bits/ 8 <0x12 0x34>;
    #|};
  let root = root_of(src)
  inspect(show_value(find_prop(root, "code").value), content="/bits/ 8 <18 52>")
}

///|
/// Comments and odd whitespace must not affect the result.
test "comments are skipped" {
  let src =
    #|// a line comment
    #|/dts-v1/;
    #|/* a block
    #|   comment spanning lines */
    #|/ {
    #|  model = "x"; // trailing
    #|};
  let root = root_of(src)
  inspect(show_value(find_prop(root, "model").value), content="\"x\"")
}

///|
/// The two realistic fixtures must parse. These are the same files dtc
/// compiles to the DTBs the binary reader is tested against.
test "fixtures parse" {
  for name in ["minimal.dts", "nested.dts"] {
    let src = @fs.read_file_to_string("internal/fixtures/" + name)
    let file = parse_source(src)
    inspect(file.root.children.length() > 0, content="true")
    inspect(file.is_plugin, content="false")
  }
}

///|
/// A file without the version directive is not a device tree source.
test "missing version directive" {
  let out = try {
    let _ = parse_source("/ { };")
    "accepted"
  } catch {
    e => e.to_string()
  }
  inspect(out, content="1:1: missing /dts-v1/; directive")
}

///|
/// A node body missing its closing semicolon is the most common hand-written
/// error, and the message names it rather than blaming the brace.
test "missing semicolon after node" {
  let out = try {
    let _ = parse_source("/dts-v1/; / { a { }; b { } };")
    "accepted"
  } catch {
    e => e.to_string()
  }
  inspect(out, content="1:28: expected ';' after '}', found '}'")
}

///|
/// A cell wider than 32 bits has no encoding, so it is rejected at parse time
/// rather than truncated.
test "cell too wide" {
  let out = try {
    let _ = parse_source("/dts-v1/; / { a = <0x100000000>; };")
    "accepted"
  } catch {
    e => e.to_string()
  }
  inspect(out, content="1:20: cell value 4294967296 does not fit in 32 bits")
}

///|
/// `/incbin/` without a reader says so, rather than pretending the file is
/// empty or failing with a message about the source text.
///
/// A browser page has no file system, so this is the path a source pasted into
/// one takes. The message has to name the problem as the caller's, not the
/// source's.
test "incbin without a reader is reported" {
  let out = try {
    let _ = parse_source("/dts-v1/; / { a = /incbin/(\"x\"); };")
    "accepted"
  } catch {
    e => e.to_string()
  }
  inspect(
    out,
    content="1:19: /incbin/ cannot be resolved here: no file reader was supplied (the browser builds have none)",
  )
}

///|
/// Compiles a source that uses `/incbin/`, with the file supplied from a map.
fn compile_incbin(source : String, files : Map[String, Bytes]) -> Bytes raise {
  let read = (path : String) => {
    match files.get(path) {
      Some(data) => Ok(data)
      None => Err("not found")
    }
  }
  let expanded = expand_source(source, "", read_string_none)
  encode_blob(resolve_references(parse_source_with_files(expanded, read)))
}

///|
/// The include expander's reader, for a source with no `/include/` in it.
fn read_string_none(_path : String) -> Result[String, String] {
  Err("not found")
}

///|
/// A helper that turns a string into the bytes a reader hands back.
fn as_bytes(text : String) -> Bytes {
  let out : Array[Byte] = []
  for i in 0..<text.length() {
    out.push(text.get_char(i).unwrap().to_int().to_byte())
  }
  Bytes::from_array(out)
}

///|
/// `/incbin/` with no offset or length takes the whole file.
test "incbin takes the whole file" {
  let files : Map[String, Bytes] = Map([("data.bin", as_bytes("ABCDEFGHIJ"))])
  let blob = compile_incbin(
    "/dts-v1/; / { f = /incbin/(\"data.bin\"); };", files,
  )
  let tree = parse_tree(blob)
  inspect(tree.root.properties[0].value.length(), content="10")
}

///|
/// The file's bytes are used as they are, whatever they are.
///
/// This is why the reader hands back `Bytes` rather than a string: an embedded
/// blob is usually not text, and these bytes are not valid UTF-8. Reading the
/// file as a string would either fail or substitute replacement characters,
/// and both produce a blob that is not dtc's.
test "incbin keeps bytes that are not text" {
  let files : Map[String, Bytes] = Map([
    (
      "raw.bin",
      Bytes::from_array([0xFF, 0xFE, 0x00, 0x80, 0xC3, 0x28, 0xA0, 0xA1]),
    ),
  ])
  let blob = compile_incbin(
    "/dts-v1/; / { f = /incbin/(\"raw.bin\"); };", files,
  )
  let tree = parse_tree(blob)
  let value = tree.root.properties[0].value
  inspect(value.length(), content="8")
  inspect(value.at(0).to_int(), content="255")
  inspect(value.at(2).to_int(), content="0")
  inspect(value.at(7).to_int(), content="161")
}

///|
/// The offset and length select a slice, and a length past the end is cut
/// short rather than refused — dtc reads to end of file.
test "incbin takes a slice" {
  let files : Map[String, Bytes] = Map([("data.bin", as_bytes("ABCDEFGHIJ"))])
  for
    (args, want) in [
      ("\"data.bin\", 2, 4", "4"),
      ("\"data.bin\", 0, 0", "0"),
      ("\"data.bin\", 0, 100", "10"),
      ("\"data.bin\", 10, 4", "0"),
      ("\"data.bin\", 20, 4", "0"),
    ] {
    let blob = compile_incbin("/dts-v1/; / { f = /incbin/(\{args}); };", files)
    let tree = parse_tree(blob)
    inspect(tree.root.properties[0].value.length(), content=want)
  }
}

///|
/// A parenthesised negative length is a huge unsigned count, which selects
/// everything from the offset — the bytes dtc produces for `(-1)`.
test "incbin accepts a parenthesised negative count" {
  let files : Map[String, Bytes] = Map([("data.bin", as_bytes("ABCDEFGHIJ"))])
  let blob = compile_incbin(
    "/dts-v1/; / { f = /incbin/(\"data.bin\", 2, (-1)); };", files,
  )
  let tree = parse_tree(blob)
  inspect(tree.root.properties[0].value.length(), content="8")
}

///|
/// A bare `-1` is not a constant, so it is a syntax error — the same
/// distinction dtc's grammar draws.
test "incbin rejects a bare negative offset" {
  let files : Map[String, Bytes] = Map([("data.bin", as_bytes("ABCDEFGHIJ"))])
  let out = try {
    let _ = compile_incbin(
      "/dts-v1/; / { f = /incbin/(\"data.bin\", -1, 3); };", files,
    )
    "accepted"
  } catch {
    e => e.to_string()
  }
  inspect(out.contains("expected an offset"), content="true")
}

///|
/// One argument is neither the no-argument form nor the two-argument one.
test "incbin rejects a single argument" {
  let files : Map[String, Bytes] = Map([("data.bin", as_bytes("ABCDEFGHIJ"))])
  let out = try {
    let _ = compile_incbin(
      "/dts-v1/; / { f = /incbin/(\"data.bin\", 3); };", files,
    )
    "accepted"
  } catch {
    e => e.to_string()
  }
  inspect(
    out.contains("expected ',' before the /incbin/ length"),
    content="true",
  )
}

///|
/// A file the reader cannot supply is reported with its name.
test "incbin names a missing file" {
  let out = try {
    let _ = compile_incbin(
      "/dts-v1/; / { f = /incbin/(\"absent.bin\"); };",
      Map([]),
    )
    "accepted"
  } catch {
    e => e.to_string()
  }
  inspect(out.contains("absent.bin"), content="true")
  inspect(out.contains("not found"), content="true")
}

///|
/// A relative path resolves against the file the directive was written in, not
/// the top-level one.
///
/// The `origins` table is what makes this possible: after `/include/` splices
/// a file in, the line still knows which file it came from.
test "incbin resolves relative to its own file" {
  let files : Map[String, Bytes] = Map([("board/one.bin", as_bytes("XY"))])
  let read = (path : String) => {
    match files.get(path) {
      Some(data) => Ok(data)
      None => Err("not found")
    }
  }
  let expanded : ExpandedSource = {
    text: "/dts-v1/; / { f = /incbin/(\"one.bin\"); };",
    origins: ["board/board.dts"],
  }
  let blob = encode_blob(
    resolve_references(parse_source_with_files(expanded, read)),
  )
  inspect(parse_tree(blob).root.properties[0].value.length(), content="2")
}

///|
/// `/memreserve/` is recorded separately from the node tree.
test "memreserve" {
  let src =
    #|/dts-v1/;
    #|/memreserve/ 0x10000000 0x4000;
    #|/ { };
  let file = parse_source(src)
  inspect(file.memreserves.length(), content="1")
  inspect(file.memreserves[0].0, content="268435456")
  inspect(file.memreserves[0].1, content="16384")
}

///|
/// Escapes decode the way dtc's `get_escape_char` does.
///
/// An octal escape is one to three digits, so `\101` is `A` and `\7` is a
/// bell. An escape with no meaning is the character itself: dtc emits `q` for
/// `\q` rather than refusing it, and a source written for dtc may rely on
/// that. Both forms were wrong before — the octal one was refused and the
/// unknown one too, which made this compiler stricter than the tool it claims
/// to match, and stricter in a way that silently changed a string's bytes.
test "escapes follow dtc's escape table" {
  let root = root_of("/dts-v1/; / { a = \"\\101\\7\\12\\0\"; };")
  match find_prop(root, "a").value.parts[0] {
    Text(s) => {
      inspect(s.length(), content="4")
      inspect(s.get_char(0).unwrap().to_int(), content="65")
      inspect(s.get_char(1).unwrap().to_int(), content="7")
      inspect(s.get_char(2).unwrap().to_int(), content="10")
      inspect(s.get_char(3).unwrap().to_int(), content="0")
    }
    _ => raise Failure("not text")
  }
}

///|
/// An unknown escape is the character itself, which is what dtc does.
test "an unknown escape stands for its character" {
  let root = root_of("/dts-v1/; / { a = \"\\q\\z\"; };")
  match find_prop(root, "a").value.parts[0] {
    Text(s) => {
      inspect(s.length(), content="2")
      inspect(s.get_char(0).unwrap().to_int(), content="113")
      inspect(s.get_char(1).unwrap().to_int(), content="122")
    }
    _ => raise Failure("not text")
  }
}

///|
/// An octal escape stops at the first digit that is not octal.
///
/// `\08` is a NUL followed by a literal `8`, which is what `strtol` does when
/// it parses the octal number. Reading both digits as one value would produce
/// a single wrong byte instead of two right ones. The old code got this case
/// silently wrong rather than refusing it, which is worse.
test "an octal escape stops at a non-octal digit" {
  let root = root_of("/dts-v1/; / { a = \"\\08\"; };")
  match find_prop(root, "a").value.parts[0] {
    Text(s) => {
      inspect(s.length(), content="2")
      inspect(s.get_char(0).unwrap().to_int(), content="0")
      inspect(s.get_char(1).unwrap().to_int(), content="56")
    }
    _ => raise Failure("not text")
  }
}

///|
/// A character literal uses the same escape table as a string.
test "character literals share the escape table" {
  let root = root_of("/dts-v1/; / { a = <('\\101') ('\\q')>; };")
  match find_prop(root, "a").value.parts[0] {
    Cells(cells) => {
      inspect(cells[0], content="65")
      inspect(cells[1], content="113")
    }
    _ => raise Failure("not cells")
  }
}

///|
/// A literal with a leading zero is octal, as it is in C.
///
/// dtc hands the token to `strtoul(..., 0, 0)`, which reads a leading `0` as
/// octal. So `010` is 8, not ten, and `017777` is 0x1fff. Reading these as
/// decimal silently produced the wrong value with no error — the worst kind of
/// divergence for a register address that a source spelled the C way.
test "a leading zero makes a literal octal" {
  let root = root_of("/dts-v1/; / { a = <010 017777 0777 0>; };")
  match find_prop(root, "a").value.parts[0] {
    Cells(cells) => {
      inspect(cells[0], content="8")
      inspect(cells[1], content="8191")
      inspect(cells[2], content="511")
      inspect(cells[3], content="0")
    }
    _ => raise Failure("not cells")
  }
}

///|
/// A digit that is not octal ends the literal as an error, not a truncation.
///
/// `08` has no meaning in base 8, and dtc rejects the whole literal rather
/// than reading the `0` and leaving the `8`.
test "08 is not a number" {
  let out = try {
    let _ = parse_source("/dts-v1/; / { a = <08>; };")
    "accepted"
  } catch {
    e => e.to_string()
  }
  inspect(out.contains("bad number"), content="true")
}

///|
/// A string holding characters outside ASCII keeps their bytes.
///
/// The blob stores bytes and dtc copies the source's UTF-8 through unchanged.
/// Encoding each `Char` as one byte kept only the low eight bits, so `é`
/// became `0xe9` — not valid UTF-8 and not what the source said.
test "a non-ASCII string keeps its UTF-8 bytes" {
  let root = root_of("/dts-v1/; / { a = \"café\"; };")
  match find_prop(root, "a").value.parts[0] {
    Text(s) => inspect(s, content="café")
    _ => raise Failure("not text")
  }
}

///|
/// A character outside the BMP does not abort the encode.
///
/// MoonBit indexes strings by UTF-16 unit, so an emoji covers two positions
/// and `get_char` has no value at the second. Unwrapping there killed the
/// process on any source holding one.
test "a string with an emoji compiles" {
  let root = root_of("/dts-v1/; / { a = \"x🔥y\"; };")
  match find_prop(root, "a").value.parts[0] {
    Text(s) => inspect(s.length() > 0, content="true")
    _ => raise Failure("not text")
  }
}

///|
/// A label in front of a property does not attach to the next child node.
///
/// dtc's grammar attaches a `DT_LABEL` to the `propdef` that follows, and
/// `add_property` discards the labels because a property carries none that
/// reach the blob. Carrying the label forward instead put it on the next child,
/// so `-@` exported a `__symbols__` entry pointing at a node the source never
/// labelled.
test "parse: a label on a property does not reach the next child" {
  let file = export_symbols(
    parse_source(
      (
        #|/dts-v1/;
        #|/ { lab: a = <1>; c { }; };
      ),
    ),
  )
  let mut written = false
  for child in file.root.children {
    if child.name != "__symbols__" {
      continue
    }
    if child.properties.length() > 0 {
      written = true
    }
  }
  inspect(written, content="false")
}

///|
/// A label with nothing behind it is a syntax error, as it is for dtc.
test "parse: a dangling label is rejected" {
  let result = try {
    let _ = parse_source("/dts-v1/;\n/ { lab: };\n")
    "accepted"
  } catch {
    _ => "rejected"
  }
  inspect(result, content="rejected")
}

///|
/// `/omit-if-no-ref/` only precedes a subnode in dtc's grammar, so putting it in
/// front of a property is a syntax error rather than a marker with no effect.
test "parse: omit-if-no-ref before a property is rejected" {
  let result = try {
    let _ = parse_source("/dts-v1/;\n/ { /omit-if-no-ref/ a = <1>; };\n")
    "accepted"
  } catch {
    _ => "rejected"
  }
  inspect(result, content="rejected")
}

///|
/// `/bits/` arrays take expressions, and a negative value is masked to the
/// element width.
///
/// The kernel writes `qcom,phy-rescode-offset-top = /bits/ 8 <(-13) ...>` in
/// the Qualcomm display trees. `(-13)` evaluates to a signed 64-bit value and
/// dtc keeps the low eight bits, 0xf3.
test "parse: an expression in a /bits/ array" {
  let blob = encode_blob(
    parse_source("/dts-v1/;\n/ { p = /bits/ 8 <(-13) 200>; };\n"),
  )
  let tree = parse_tree(blob)
  for c in tree.root.children {
    if c.name != "__root__" {
      continue
    }
  }
  // Re-encode through the emitter and check the byte pair.
  let text = emit_source(tree)
  inspect(text.contains("p = [f3 c8];"), content="true")
}

///|
/// `/bits/ 64` keeps all 64 bits of a negative expression.
///
/// `mask_to_width` went through `Int` on its way to the mask, and MoonBit's
/// `Int` is 32 bits: `(-2)` at width 64 came out as `0x00000000fffffffe`
/// where dtc writes `0xfffffffffffffffe`.
test "parse: a negative 64-bit /bits/ value keeps its high half" {
  let blob = encode_blob(
    parse_source("/dts-v1/;\n/ { p = /bits/ 64 <(-2)>; };\n"),
  )
  let tree = parse_tree(blob)
  let text = emit_source(tree)
  inspect(text.contains("p = <0xffffffff 0xfffffffe>;"), content="true")
}

///|
/// A `&{label/path}` self patch resolves relative to the node the label names.
///
/// The stm32 kernel board files patch a pin group they declared themselves:
/// `&{ethernet0_rmii_pins_a/pins1} { ... }`. Taking the braced text as a path
/// made the target look like a node named after the label, and the patch
/// failed with "does not exist".
test "parse: a label-relative self patch resolves" {
  let blob = encode_blob(
    parse_source(
      (
        #|/dts-v1/;
        #|/ {
        #|  soc { gpio: gpio { pins1 { state = "default"; }; }; };
        #|};
        #|&{gpio/pins1} { bias = <1>; };
      ),
    ),
  )
  let text = emit_source(parse_tree(blob))
  inspect(text.contains("bias = <0x01>;"), content="true")
}
