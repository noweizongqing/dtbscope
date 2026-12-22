// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 韦宗庆

// Structural check tests.
//
// The expected behaviour for every case here was read off dtc 1.8.1 by
// building the same tree and recording what it printed, not inferred from the
// specification. Three of the rules have a condition that is genuinely
// surprising and that this file pins on purpose:
//
//   - `#address-cells` does not inherit past a node that does not declare it;
//   - the node-name and property-name character sets differ, so `@` is legal
//     in one and not the other;
//   - `avoid_unnecessary_addr_size` needs *both* cell properties, not either.
//
// A blob is built here rather than parsed from source in the cases where dtc's
// own parser refuses the source, so the check is exercised on the shape it is
// meant to catch.

///|
/// Builds a blob from a source string via the parser, so a test does not need
/// dtc at run time.
fn blob_of(source : String) -> Bytes raise {
  let source = "/dts-v1/;\n" + source
  let file = parse_source(source)
  encode_blob(resolve_references(file))
}

///|
/// Checks a source string and returns the report.
fn checked(source : String) -> Report raise {
  check_tree(parse_tree(blob_of(source)), false)
}

///|
/// Whether the report contains a finding with this rule and path.
///
/// Matching on the rule name only would pass when the finding is on the wrong
/// node, which is the mistake a path-based report invites.
fn has(report : Report, rule : String, path : String) -> Bool {
  for f in report.findings {
    if f.rule == rule && f.path == path {
      return true
    }
  }
  false
}

///|
/// A root holding two children with the same name.
///
/// Built as a node tree rather than parsed from source, because the source
/// parser rejects the duplicate before any check runs — the check exists for a
/// blob read back off a board, where the parser is not in the path.
fn dupe_root() -> Node {
  {
    name: "",
    properties: [],
    children: [
      { name: "dupe", properties: [], children: [], },
      { name: "dupe", properties: [], children: [], },
    ],
  }
}

///|
/// Wraps a root in the tree a blob reader would produce.
fn wrap_tree(root : Node) -> Tree {
  { root, warnings: [], memreserves: [], }
}

///|
/// A tree with a well-formed bus and no defects, used as the quiet baseline.
///
/// Every negative case below differs from this by one thing, so a rule that
/// fires when it should not is visible as an extra finding on a tree that
/// otherwise reports nothing.
const CLEAN : String =
  #|/ {
  #|  #address-cells = <1>;
  #|  #size-cells = <1>;
  #|  compatible = "example,clean";
  #|
  #|  soc {
  #|    compatible = "simple-bus";
  #|    #address-cells = <1>;
  #|    #size-cells = <1>;
  #|    ranges;
  #|
  #|    serial@1000 {
  #|      compatible = "ns16550a";
  #|      reg = <0x1000 0x100>;
  #|    };
  #|  };
  #|};

///|
/// The baseline reports nothing, so every test below is measuring its own
/// defect rather than a constant background.
test "check: a clean tree has no findings" {
  let report = checked(CLEAN)
  inspect(report.findings.length(), content="0")
  inspect(report.has_errors(), content="false")
}

///|
/// Two children with the same name are an error, and it is reported at the
/// node rather than at the parent.
test "check: duplicate node names" {
  let report = check_tree(wrap_tree(dupe_root()), false)
  inspect(has(report, "duplicate_node_names", "/dupe"), content="true")
  inspect(report.has_errors(), content="true")
}

///|
/// Two properties with the same name on one node are an error.
test "check: duplicate property names" {
  let report = checked(
    (
      #|/ {
      #|  x = <1>;
      #|  x = <2>;
      #|};
    ),
  )
  inspect(has(report, "duplicate_property_names", "/"), content="true")
  inspect(report.has_errors(), content="true")
}

///|
/// A child whose name matches a property of the same parent is a warning.
///
/// The root is included: `/thing = "x"; thing { };` is legal and reports here,
/// which is why `check_root` runs this rule and not only `check_one_node`.
test "check: node name equals a sibling property name" {
  let report = checked(
    (
      #|/ {
      #|  thing = "x";
      #|  thing { };
      #|};
    ),
  )
  inspect(has(report, "node_name_vs_property_name", "/thing"), content="true")
}

///|
/// Two nodes claiming the same phandle is an error, reported at the second.
test "check: duplicated explicit phandle" {
  let report = checked(
    (
      #|/ {
      #|  #address-cells = <1>;
      #|  #size-cells = <1>;
      #|  a@0 { reg = <0 1>; phandle = <7>; };
      #|  b@1 { reg = <1 1>; phandle = <7>; };
      #|};
    ),
  )
  inspect(has(report, "explicit_phandles", "/b@1"), content="true")
  inspect(report.has_errors(), content="true")
}

///|
/// `#address-cells` does not inherit past a node that declares nothing.
///
/// This is the rule most likely to be implemented as "walk up until you find
/// one", which would accept the child below: the root says 1/1 and the child's
/// 8-byte `reg` fits that. dtc does a direct lookup on the parent and falls
/// back to 2/1, so it reports the length as invalid, and so does this.
test "check: address cells do not inherit through a node that omits them" {
  let report = checked(
    (
      #|/ {
      #|  #address-cells = <1>;
      #|  #size-cells = <1>;
      #|  bus {
      #|    child@1000 {
      #|      reg = <0x1000 0x100>;
      #|    };
      #|  };
      #|};
    ),
  )
  inspect(has(report, "reg_format", "/bus/child@1000"), content="true")
  inspect(
    has(report, "avoid_default_addr_size", "/bus/child@1000"),
    content="true",
  )
}

///|
/// A parent that does declare 1/1 makes the same child correct.
///
/// The control case for the test above: without it, a checker that reported
/// every `reg` would pass.
test "check: a parent that declares its cells makes the child correct" {
  let report = checked(
    (
      #|/ {
      #|  #address-cells = <1>;
      #|  #size-cells = <1>;
      #|  bus {
      #|    #address-cells = <1>;
      #|    #size-cells = <1>;
      #|    child@1000 {
      #|      reg = <0x1000 0x100>;
      #|    };
      #|  };
      #|};
    ),
  )
  inspect(report.findings.length(), content="0")
}

///|
/// A node with a unit address but no `reg` is a warning, and so is the
/// converse.
test "check: unit address and reg must agree on presence" {
  let report = checked(
    (
      #|/ {
      #|  #address-cells = <1>;
      #|  #size-cells = <1>;
      #|  has@1000 { };
      #|  noreg { reg = <0x2000 0x10>; };
      #|};
    ),
  )
  inspect(has(report, "unit_address_vs_reg", "/has@1000"), content="true")
  inspect(has(report, "unit_address_vs_reg", "/noreg"), content="true")
}

///|
/// A unit address with a leading zero is a warning.
test "check: leading zero in a unit address" {
  let report = checked(
    (
      #|/ {
      #|  #address-cells = <1>;
      #|  #size-cells = <1>;
      #|  n@01000 { reg = <0x1000 0x10>; };
      #|};
    ),
  )
  inspect(has(report, "unit_address_format", "/n@01000"), content="true")
}

///|
/// Two children of one parent sharing a unit address is a warning; the same
/// address under two different parents is not.
///
/// The scoping is the point: a PCIe bus and an AXI bus both put devices at
/// address 0, and a check that compared across parents would report every real
/// board file.
test "check: duplicate unit address is scoped to one parent" {
  let same_parent = checked(
    (
      #|/ {
      #|  #address-cells = <1>;
      #|  #size-cells = <1>;
      #|  a@1000 { reg = <0x1000 0x10>; };
      #|  b@1000 { reg = <0x1000 0x10>; };
      #|};
    ),
  )
  inspect(has(same_parent, "unique_unit_address", "/b@1000"), content="true")
  let different_parents = checked(
    (
      #|/ {
      #|  #address-cells = <1>;
      #|  #size-cells = <1>;
      #|  p1 {
      #|    #address-cells = <1>;
      #|    #size-cells = <1>;
      #|    a@1000 { reg = <0x1000 0x10>; };
      #|  };
      #|  p2 {
      #|    #address-cells = <1>;
      #|    #size-cells = <1>;
      #|    b@1000 { reg = <0x1000 0x10>; };
      #|  };
      #|};
    ),
  )
  inspect(different_parents.findings.length(), content="0")
}

///|
/// `simple_bus_reg` reads the whole address, not just its first cell.
///
/// The two-cell case is the one that catches a one-word implementation: the
/// node is named `@fff01000` and the first word is zero, so reading one word
/// expects `@0` and reports a correct tree.
test "check: simple-bus compares against the whole address" {
  let one_cell = checked(
    (
      #|/ {
      #|  #address-cells = <1>;
      #|  #size-cells = <1>;
      #|  soc {
      #|    compatible = "simple-bus";
      #|    #address-cells = <1>;
      #|    #size-cells = <1>;
      #|    ranges;
      #|    wrong@5000 { reg = <0x6000 0x100>; };
      #|  };
      #|};
    ),
  )
  inspect(has(one_cell, "simple_bus_reg", "/soc/wrong@5000"), content="true")
  let two_cells = checked(
    (
      #|/ {
      #|  #address-cells = <2>;
      #|  #size-cells = <2>;
      #|  soc {
      #|    compatible = "simple-bus";
      #|    #address-cells = <2>;
      #|    #size-cells = <2>;
      #|    ranges;
      #|    right@fff01000 { reg = <0x0 0xfff01000 0x0 0x1000>; };
      #|  };
      #|};
    ),
  )
  inspect(
    has(two_cells, "simple_bus_reg", "/soc/right@fff01000"),
    content="false",
  )
}

///|
/// `avoid_unnecessary_addr_size` needs both cell properties.
///
/// dtc fires only when the pair is present. A node declaring just
/// `#address-cells` is not reported by this rule, and treating it as "either"
/// reports trees dtc accepts.
test "check: unnecessary address cells need both properties" {
  let both = checked(
    (
      #|/ {
      #|  unnecessary {
      #|    #address-cells = <1>;
      #|    #size-cells = <1>;
      #|    leaf { };
      #|  };
      #|};
    ),
  )
  inspect(
    has(both, "avoid_unnecessary_addr_size", "/unnecessary"),
    content="true",
  )
  let only_one = checked(
    (
      #|/ {
      #|  only_ac {
      #|    #address-cells = <1>;
      #|    leaf { };
      #|  };
      #|};
    ),
  )
  inspect(
    has(only_one, "avoid_unnecessary_addr_size", "/only_ac"),
    content="false",
  )
}

///|
/// An empty `ranges` whose widths disagree with the parent's is a warning.
///
/// An empty `ranges` is the "identity mapping" spelling, and it is only an
/// identity when the two sides use the same widths.
test "check: empty ranges must match the parent widths" {
  let report = checked(
    (
      #|/ {
      #|  #address-cells = <1>;
      #|  #size-cells = <1>;
      #|  bus {
      #|    #address-cells = <2>;
      #|    #size-cells = <1>;
      #|    ranges;
      #|  };
      #|};
    ),
  )
  inspect(has(report, "ranges_format", "/bus"), content="true")
}

///|
/// A non-empty `ranges` whose length is not a whole number of triples is a
/// warning.
test "check: ranges length must be a whole number of triples" {
  let report = checked(
    (
      #|/ {
      #|  #address-cells = <1>;
      #|  #size-cells = <1>;
      #|  bus {
      #|    #address-cells = <1>;
      #|    #size-cells = <1>;
      #|    ranges = <0x0 0x4000>;
      #|  };
      #|};
    ),
  )
  inspect(has(report, "ranges_format", "/bus"), content="true")
}

///|
/// An overlay's address-shaped rules are skipped.
///
/// A fragment's unit address and `reg` only mean something after the loader
/// has merged it into a base tree, so checking them against the fragment alone
/// reports the overlay's own structure. The name rules still run, because those
/// are about the blob and hold either way.
test "check: overlay mode skips rules that need a complete tree" {
  let source =
    #|/dts-v1/;
    #|/plugin/;
    #|/ {
    #|  fragment@0 {
    #|    __overlay__ {
    #|      status = "okay";
    #|    };
    #|  };
    #|};
  let blob = encode_blob(build_overlay(parse_source(source)))
  let report = check_tree(parse_tree(blob), true)
  inspect(has(report, "unit_address_vs_reg", "/fragment@0"), content="false")
  let as_plain = check_tree(parse_tree(blob), false)
  inspect(has(as_plain, "unit_address_vs_reg", "/fragment@0"), content="true")
}

///|
/// A dangling phandle is caught when the source is compiled, not when the blob
/// is checked.
///
/// The blob carries a plain cell where a reference used to be, and nothing in
/// it says whether `0x99` was a phandle or an address. dtc draws the same
/// line: its `phandle_references` check runs over the markers a source parse
/// leaves behind, so `dtc -I dtb -O dtb` on the same blob reports nothing.
/// Resolution is where the reference still exists, so that is where the error
/// belongs.
test "check: a dangling phandle is rejected at resolution" {
  let out = try {
    let _ = encode_blob(
      resolve_references(
        parse_source(
          (
            #|/dts-v1/;
            #|/ {
            #|  interrupt-parent = <&nope>;
            #|};
          ),
        ),
      ),
    )
    "accepted"
  } catch {
    e => e.to_string()
  }
  inspect(out.contains("unknown label 'nope'"), content="true")
}

///|
/// Checking a blob does not report references, because a blob has none.
///
/// This is the case that made the name-based heuristic unusable: `gpios =
/// <120 0>` in a GPIO hog names no node because it is not a reference at all,
/// and a checker reading only the bytes cannot tell the two apart. The kernel
/// tree has dozens of these.
test "check: a blob with plain cells reports no reference errors" {
  let report = checked(
    (
      #|/ {
      #|  interrupt-parent = <0x99>;
      #|  hog { gpios = <120 0>; };
      #|};
    ),
  )
  inspect(report.has_errors(), content="false")
}

///|
/// A cell that names no node is not reported in a property that carries no
/// phandles.
///
/// Every `reg` in every board file is a number that matches no node, so a
/// checker that scanned all cells would report the whole tree.
test "check: addresses are not mistaken for references" {
  let report = checked(
    (
      #|/ {
      #|  #address-cells = <1>;
      #|  #size-cells = <1>;
      #|  n@1000 { reg = <0x1000 0x100>; };
      #|};
    ),
  )
  inspect(has(report, "phandle_references", "/n@1000"), content="false")
}

///|
/// The exit gate: a report with only warnings does not fail, and one with an
/// error does.
test "check: has_errors separates the two severities" {
  let warnings_only = checked(
    (
      #|/ {
      #|  #address-cells = <1>;
      #|  #size-cells = <1>;
      #|  has@1000 { };
      #|};
    ),
  )
  inspect(warnings_only.findings.length() > 0, content="true")
  inspect(warnings_only.has_errors(), content="false")
  inspect(warnings_only.count(Warning) > 0, content="true")
  inspect(warnings_only.count(Error), content="0")
}

///|
/// A finding renders in dtc's shape, so output can be diffed against it.
test "check: a finding renders like dtc's line" {
  let report = check_tree(wrap_tree(dupe_root()), false)
  inspect(
    report.findings[0].to_string(),
    content="ERROR (duplicate_node_names): /dupe: Duplicate node name",
  )
}

///|
/// The node-name and property-name character sets are not the same.
///
/// `@` separates a unit address in a node name and is illegal in a property
/// name; `#` is the reverse. Using one set for both either rejects every
/// `#address-cells` in the tree or accepts `a@b = <1>`, and neither shows up
/// unless a test uses a blob carrying the characters — the source parser
/// refuses them, so the blob has to be built as a node tree.
test "check: the two name character sets differ" {
  let bad_node : Node = { name: "a#b", properties: [], children: [], }
  let bad_prop : Property = {
    name: "a@b",
    value: b"\x00\x00\x00\x01",
    offset: 0L,
  }
  let root : Node = { name: "", properties: [bad_prop], children: [bad_node], }
  let tree : Tree = { root, warnings: [], memreserves: [], }
  let report = check_tree(tree, false)
  inspect(has(report, "node_name_chars", "/a#b"), content="true")
  inspect(has(report, "property_name_chars", "/:a@b"), content="true")
}

///|
/// A legal name uses neither rule.
///
/// The control: `#address-cells` is legal on a property and `cpu@0` is legal
/// on a node, so a checker that applied one set to both would fail here.
test "check: legal names pass both rules" {
  let cpu : Node = { name: "cpu@0", properties: [], children: [], }
  let cells : Property = {
    name: "#address-cells",
    value: b"\x00\x00\x00\x01",
    offset: 0L,
  }
  let root : Node = { name: "", properties: [cells], children: [cpu], }
  let tree : Tree = { root, warnings: [], memreserves: [], }
  let report = check_tree(tree, false)
  inspect(has(report, "node_name_chars", "/cpu@0"), content="false")
  inspect(
    has(report, "property_name_chars", "/:#address-cells"),
    content="false",
  )
}

///|
/// `alias_paths`: an alias whose value names no node is reported.
///
/// The kernel resolves aliases at boot, so one that points at nothing fails
/// there rather than in the build. dtc warns and this did not, which made the
/// checker quieter than the tool it is meant to match.
test "check: an alias that names no node" {
  let report = checked(
    (
      #|/dts-v1/;
      #|/ {
      #|  aliases { missing = "/soc/absent"; good = "/soc/uart"; };
      #|  soc { uart { }; };
      #|};
    ),
  )
  inspect(has(report, "alias_paths", "/aliases"), content="true")
  // One finding, not two: the alias that resolves is silent.
  inspect(report.count(Warning), content="1")
}

///|
/// `alias_paths`: an alias name with a capital is reported.
///
/// The name rule is separate from the path rule and fires only when the path
/// resolved, which is what dtc does — the two `FAIL` calls are sequential, the
/// second unreachable after the first.
test "check: an alias name with a capital" {
  let report = checked(
    (
      #|/dts-v1/;
      #|/ {
      #|  aliases { UartA = "/soc/uart"; };
      #|  soc { uart { }; };
      #|};
    ),
  )
  inspect(has(report, "alias_paths", "/aliases"), content="true")
}

///|
/// `alias_paths`: a trailing slash still resolves, because dtc's recursion
/// looks up the empty tail against the node it just matched.
///
/// This one is easy to get backwards. `"/a/"` splits into `a` and `""`, and
/// the recursive call receives the empty string, which returns the node — so
/// the alias is valid. `"/"` on its own is not: it is non-empty on entry, so
/// it survives the empty test, strips to nothing, and then looks for a child
/// named `""`.
test "check: alias path edge cases match dtc" {
  let trailing = checked(
    (
      #|/dts-v1/;
      #|/ {
      #|  aliases { t = "/a/"; };
      #|  a { b { }; };
      #|};
    ),
  )
  inspect(has(trailing, "alias_paths", "/aliases"), content="false")
  let root = checked(
    (
      #|/dts-v1/;
      #|/ {
      #|  aliases { r = "/"; };
      #|};
    ),
  )
  inspect(has(root, "alias_paths", "/aliases"), content="true")
}

///|
/// `simple_bus_reg`: a child of a simple bus with neither `reg` nor `ranges`.
///
/// The old test asked whether the child itself had a unit name, so the common
/// case — `dev@1000` with no `reg` — slipped through, and the one it did catch
/// was the child with no unit name, which dtc does not report at the top level.
test "check: a simple bus child without reg" {
  let report = checked(
    (
      #|/dts-v1/;
      #|/ {
      #|  soc {
      #|    compatible = "simple-bus";
      #|    #address-cells = <1>;
      #|    #size-cells = <1>;
      #|    dev@1000 { };
      #|  };
      #|};
    ),
  )
  inspect(has(report, "simple_bus_reg", "/soc/dev@1000"), content="true")
}

///|
/// `simple_bus_reg`: a child with a matching `reg` is silent.
test "check: a simple bus child with a correct reg" {
  let report = checked(
    (
      #|/dts-v1/;
      #|/ {
      #|  soc {
      #|    compatible = "simple-bus";
      #|    #address-cells = <1>;
      #|    #size-cells = <1>;
      #|    dev@1000 { reg = <0x1000 0x10>; };
      #|  };
      #|};
    ),
  )
  inspect(has(report, "simple_bus_reg", "/soc/dev@1000"), content="false")
}
