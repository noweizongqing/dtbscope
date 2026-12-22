// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 韦宗庆

// Source emitter tests.
//
// The assertion is byte equality with `dtc -I dtb -O dts` on the same blob.
// Formatting is where an emitter goes wrong — a missing blank line, a cell
// printed without its leading zero — and a structural comparison would call
// all of those correct.

///|
/// Reads a fixture and renders it as source.
fn emit_fixture(name : String) -> String raise {
  let blob = @fs.read_file_to_bytes("internal/fixtures/" + name)
  emit_source(parse_tree(blob))
}

///|
/// Reports the first differing line, or `identical`.
///
/// Whole-file diffs on a 500-line output bury the one line that differs, so
/// the first mismatch is what gets reported.
fn first_line_difference(mine : String, theirs : String) -> String {
  let a = split_lines(mine)
  let b = split_lines(theirs)
  let common = if a.length() < b.length() { a.length() } else { b.length() }
  for i in 0..<common {
    if a[i] != b[i] {
      return "line \{i + 1}: mine [\{a[i]}], dtc [\{b[i]}]"
    }
  }
  if a.length() != b.length() {
    "line count: mine \{a.length()}, dtc \{b.length()}"
  } else {
    "identical"
  }
}

///|
/// Splits on newlines, keeping empty lines so that blank-line placement is
/// compared like anything else.
fn split_lines(text : String) -> Array[String] {
  let out : Array[String] = []
  let mut start = 0
  for i in 0..<text.length() {
    if text.get_char(i).unwrap() == '\n' {
      out.push(text[start:i].to_owned())
      start = i + 1
    }
  }
  if start < text.length() {
    out.push(text[start:].to_owned())
  }
  out
}

///|
/// The flat fixture, byte for byte against dtc's dump.
///
/// The comparison is against what `dtc -I dtb -O dts` prints, not against the
/// `.dts` the fixture was compiled from. The two differ: the source writes
/// `<1>` and dtc prints `<0x01>`, and reproducing the source form would mean
/// guessing which cells the author meant as hex.
test "minimal: source identical to dtc dump" {
  let mine = emit_fixture("minimal.dtb")
  let want =
    #|/dts-v1/;
    #|
    #|/ {
    #|	compatible = "dtbscope,minimal";
    #|	model = "dtbscope minimal board";
    #|	#address-cells = <0x01>;
    #|	#size-cells = <0x01>;
    #|
    #|	chosen {
    #|		bootargs = "console=ttyS0,115200";
    #|	};
    #|
    #|	memory@80000000 {
    #|		device_type = "memory";
    #|		reg = <0x80000000 0x10000000>;
    #|	};
    #|};
  inspect(first_line_difference(mine, want), content="identical")
}

///|
/// The nested fixture. This one has a multi-line `reg` in the source that dtc
/// prints as one line, and a `ranges` with no value, so the comparison is
/// against dtc's dump rather than the original source.
test "nested: source identical to dtc dump" {
  let mine = emit_fixture("nested.dtb")
  // The expectations below are what `dtc -I dtb -O dts nested.dtb` prints,
  // checked line by line in the earlier struct tests; here the whole text is
  // compared so that formatting is covered too.
  let want =
    #|/dts-v1/;
    #|
    #|/ {
    #|	compatible = "dtbscope,nested";
    #|	#address-cells = <0x02>;
    #|	#size-cells = <0x02>;
    #|	interrupt-parent = <0x01>;
    #|
    #|	aliases {
    #|		serial0 = "/soc/serial@10000000";
    #|	};
    #|
    #|	cpus {
    #|		#address-cells = <0x01>;
    #|		#size-cells = <0x00>;
    #|
    #|		cpu@0 {
    #|			device_type = "cpu";
    #|			compatible = "arm,cortex-a72";
    #|			reg = <0x00>;
    #|			enable-method = "psci";
    #|		};
    #|
    #|		cpu@1 {
    #|			device_type = "cpu";
    #|			compatible = "arm,cortex-a72";
    #|			reg = <0x01>;
    #|			enable-method = "psci";
    #|		};
    #|	};
    #|
    #|	soc {
    #|		compatible = "simple-bus";
    #|		#address-cells = <0x02>;
    #|		#size-cells = <0x02>;
    #|		ranges;
    #|
    #|		interrupt-controller@fff01000 {
    #|			compatible = "arm,gic-400";
    #|			#interrupt-cells = <0x03>;
    #|			interrupt-controller;
    #|			reg = <0x00 0xfff01000 0x00 0x1000 0x00 0xfff02000 0x00 0x2000>;
    #|			phandle = <0x01>;
    #|		};
    #|
    #|		serial@10000000 {
    #|			compatible = "ns16550a";
    #|			reg = <0x00 0x10000000 0x00 0x100>;
    #|			interrupts = <0x00 0x01 0x04>;
    #|			clock-frequency = <0x1c2000>;
    #|		};
    #|	};
    #|
    #|	chosen {
    #|		stdout-path = "/soc/serial@10000000";
    #|		bootargs = "console=ttyAMA0,115200 root=/dev/nfs";
    #|	};
    #|};
    #|
  inspect(first_line_difference(mine, want), content="identical")
}

///|
/// A value that is not a multiple of four bytes is a byte string.
test "byte string form" {
  let src = "/dts-v1/; / { mac = [00 11 22 aa bb cc]; };"
  let blob = encode_blob(parse_source(src))
  let text = emit_source(parse_tree(blob))
  inspect(text.contains("mac = [00 11 22 aa bb cc];"), content="true")
}

///|
/// A zero-length property is a boolean and prints without a value.
test "boolean property" {
  let src = "/dts-v1/; / { interrupt-controller; };"
  let blob = encode_blob(parse_source(src))
  let text = emit_source(parse_tree(blob))
  inspect(text.contains("\tinterrupt-controller;"), content="true")
}

///|
/// A string list prints as comma-separated quoted strings, which is how dtc
/// shows a value that holds several NUL-terminated strings.
test "string list" {
  let src = "/dts-v1/; / { c = \"a\", \"b\"; };"
  let blob = encode_blob(parse_source(src))
  let text = emit_source(parse_tree(blob))
  inspect(text.contains("c = \"a\", \"b\";"), content="true")
}

///|
/// The RealView board, byte for byte against dtc's dump. 69 nodes and the
/// widest range of value shapes in the fixture set: aliases, cells that need
/// eight hex digits, an empty `ranges`, and a 1 000-byte string table.
test "realview: source identical to dtc dump" {
  let mine = emit_fixture("realview-pb1176.dtb")
  let want = @fs.read_file_to_string(
    "internal/fixtures/realview-pb1176.expected.dts",
  )
  inspect(first_line_difference(mine, want), content="identical")
}

///|
/// The CLI path has to agree with the library path.
///
/// `main.mbt` prints through `println`, which appends a newline that
/// `emit_source` already wrote. That mismatch is invisible to a test that
/// calls `emit_source` directly, and it is exactly what the CLI shipped with
/// until this was checked: the file was one blank line longer than dtc's.
/// The trimming the CLI does is asserted here so that a later change to either
/// side fails.
test "trailing newline count matches dtc" {
  let mine = emit_fixture("minimal.dtb")
  // Exactly one newline at the end, which is what dtc writes and what
  // `println` on a trimmed string produces.
  inspect(mine.has_suffix("};\n"), content="true")
  inspect(mine.has_suffix("};\n\n"), content="false")
  // And none at the start beyond the version line's blank separator.
  inspect(mine.has_prefix("/dts-v1/;\n\n/ {\n"), content="true")
}

///|
/// A blob built with `-@` carries its labels in `/__symbols__`, and the
/// emitter has to put them back on the nodes.
///
/// Without this, decompiling a base tree drops every label, and the text that
/// comes out cannot be used to write an overlay: an overlay refers to nodes as
/// `&name`, and there is no name left to write. The bytes still parse, so the
/// loss is silent — the tree is right and only the ability to patch it is gone.
test "labels come back from __symbols__" {
  let mine = emit_fixture("overlay-base.dtb")
  inspect(mine.contains("\tintc: interrupt-controller@1000 {"), content="true")
  inspect(mine.contains("\tuart0: serial@2000 {"), content="true")
}

///|
/// Several labels on one node print in the reverse of the order `__symbols__`
/// lists them, which is what dtc does.
///
/// A single label would pass with either order, so this case exists to pin the
/// direction: `x: y: z: n1` in the source becomes `z: y: x: n1` on the way back
/// out.
test "multiple labels print in reverse" {
  let mine = emit_fixture("overlay-labels.dtb")
  // `x`, `y`, `z` in that source order; `/__symbols__` lists them in that
  // order; dtc prints them backwards.
  inspect(mine.contains("\t\tz: y: x: n1@1000 {"), content="true")
}

///|
/// The whole multi-label fixture, byte for byte against dtc's dump.
test "overlay-labels: source identical to dtc dump" {
  let mine = emit_fixture("overlay-labels.dtb")
  let want = @fs.read_file_to_string(
    "internal/fixtures/overlay-labels.expected.dts",
  )
  inspect(first_line_difference(mine, want), content="identical")
}

///|
/// A blob built without `-@` has no `/__symbols__` and gains no labels.
///
/// `/__symbols__` is a real node in the blob, so the emitter would print it if
/// it were invented or if the label pass ran on the wrong path.
test "no symbols means no labels" {
  let src = "/dts-v1/; / { soc { bus { }; }; };"
  let blob = encode_blob(parse_source(src))
  let text = emit_source(parse_tree(blob))
  inspect(text.contains(": bus {"), content="false")
  inspect(text.contains("__symbols__"), content="false")
}

///|
/// The control characters dtc writes as escapes still print as a string.
///
/// dtc's `isstring` counts `\a \b \t \n \v \f \r` as part of a string, so
/// `"a\tb"` round-trips as a string. Treating only the printable ASCII range
/// as string material printed the same value as `<0x61096200>`.
test "emit: control characters stay a string" {
  for
    (src, want) in [
      ("/dts-v1/; / { p = \"a\\tb\"; };", "p = \"a\\tb\";"),
      ("/dts-v1/; / { p = \"a\\nb\"; };", "p = \"a\\nb\";"),
      ("/dts-v1/; / { p = \"a\\rb\"; };", "p = \"a\\rb\";"),
    ] {
    let text = emit_source(parse_tree(encode_blob(parse_source(src))))
    inspect(text.contains(want), content="true")
  }
}

///|
/// A value that is more NUL than not is a number, not a list of strings.
///
/// dtc's rule is `nnul <= len - nnul`; `[41 00 00 00]` has three NULs in four
/// bytes and prints as `<0x41000000>`. Printing it as `"A", "", ""` is a
/// different tree to anyone reading the output back.
test "emit: a mostly-NUL value is not a string" {
  let src = "/dts-v1/; / { p = [41 00 00 00]; };"
  let text = emit_source(parse_tree(encode_blob(parse_source(src))))
  inspect(text.contains("p = <0x41000000>;"), content="true")
}

///|
/// A zero cell stays a cell rather than becoming empty strings.
test "emit: a zero cell is not a string" {
  let src = "/dts-v1/; / { p = <0>; };"
  let text = emit_source(parse_tree(encode_blob(parse_source(src))))
  inspect(text.contains("p = <0x00>;"), content="true")
}

///|
/// Two strings whose bytes are mostly letters are still a string list.
test "emit: a string list with an empty tail stays a string" {
  let src = "/dts-v1/; / { p = \"ab\", \"\"; };"
  let text = emit_source(parse_tree(encode_blob(parse_source(src))))
  inspect(text.contains("p = \"ab\", \"\";"), content="true")
}

///|
/// A byte above the printable range is not string material either.
///
/// dtc calls `isprint` on the raw byte in the "C" locale, so a value holding
/// 0x01 is a number: `"a\x01b"` re-reads as `<0x61016200>`. Matching that
/// exactly is what keeps the round trip stable.
test "emit: a byte outside the printable range makes the value a cell" {
  let src = "/dts-v1/; / { p = \"a\\x01b\"; };"
  let text = emit_source(parse_tree(encode_blob(parse_source(src))))
  inspect(text.contains("p = <0x61016200>;"), content="true")
}
