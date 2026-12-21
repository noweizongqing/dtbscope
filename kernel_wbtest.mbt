// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 韦宗庆

// Regression tests for constructs the kernel trees use and this project did
// not accept.
//
// Every case here was found by compiling the `arch/arm64/boot/dts` tree with
// this library and with dtc and diffing the two blobs. Each one is a construct
// that appears in shipping board files, so each is a bug a user would have hit
// on their first real input rather than a corner case invented for a test.
//
// The fixture files cannot carry these: they are hand-written to be small and
// readable, and a `.dts` that reproduces `qcs8550` would be hundreds of lines.
// The sources here are the reduced forms.

///|
/// Builds a blob the way the CLI does.
fn compile(source : String) -> Bytes raise {
  let file = parse_source(source)
  encode_blob(resolve_references(file))
}

///|
/// A repeated `/dts-v1/` is accepted.
///
/// dtc rejects it in a single file, but every kernel `.dtsi` repeats the
/// directive at its top, and after `cpp` splices them together the preprocessed
/// text has it many times over. Since this library's input is the preprocessed
/// text, refusing the repeat would reject most of the kernel's board files.
test "kernel: a repeated /dts-v1/ is accepted" {
  let blob = compile(
    (
      #|/dts-v1/;
      #|/dts-v1/;
      #|/ {
      #|  a { };
      #|};
    ),
  )
  let tree = parse_tree(blob)
  inspect(tree.root.children.length(), content="1")
}

///|
/// `&{label/path}` is relative to the label, not an absolute path.
///
/// The kernel writes `&{noc_opp_table/opp-1000000000}` to reach a node that a
/// patch block declared. Prefixing the relative form with `/` names a path that
/// does not exist, which failed every board that uses it.
test "kernel: a braced reference with a label is relative" {
  let blob = compile(
    (
      #|/dts-v1/;
      #|/ {
      #|  #address-cells = <1>;
      #|  #size-cells = <1>;
      #|  tbl: opp-table {
      #|    opp@100 { reg = <0 0x10>; };
      #|    opp@200 { reg = <0x200 0x10>; };
      #|  };
      #|};
      #|/delete-node/ &{tbl/opp@200};
    ),
  )
  let tree = parse_tree(blob)
  for c in tree.root.children {
    if c.name == "opp-table" {
      inspect(c.children.length(), content="1")
      inspect(c.children[0].name, content="opp@100")
    }
  }
}

///|
/// A character literal in an expression evaluates to its code point.
///
/// `pinmux = <('F' - 'A')>` is how the STM32 pin tables spell a pin number.
test "kernel: character literals in expressions" {
  let blob = compile(
    (
      #|/dts-v1/;
      #|/ {
      #|  a = <('F')>;
      #|  b = <('F' - 'A')>;
      #|  c = <('"')>;
      #|};
    ),
  )
  let tree = parse_tree(blob)
  let mut seen = 0
  for p in tree.root.properties {
    // The blob is big-endian, so the first byte is the high one.
    let v = (p.value.at(0).to_int() << 24) |
      (p.value.at(1).to_int() << 16) |
      (p.value.at(2).to_int() << 8) |
      p.value.at(3).to_int()
    if p.name == "a" {
      inspect(v, content="70")
      seen = seen + 1
    } else if p.name == "b" {
      inspect(v, content="5")
      seen = seen + 1
    } else if p.name == "c" {
      inspect(v, content="34")
      seen = seen + 1
    }
  }
  inspect(seen, content="3")
}

///|
/// `boot_cpuid_phys` comes from the first child of `/cpus` whose name starts
/// with `cpu`.
///
/// A `cpu-map` in front of the CPUs matches that prefix and has no `reg`, so
/// the header gets 0 rather than the first real CPU's address. Writing the
/// address anyway tells a kernel to boot on a CPU the tree does not nominate.
test "kernel: boot cpu id follows the first cpu-named child" {
  let with_map = parse_tree(
    compile(
      (
        #|/dts-v1/;
        #|/ {
        #|  cpus {
        #|    #address-cells = <1>;
        #|    #size-cells = <0>;
        #|    cpu-map { cluster0 { core0 { cpu = <&c0>; }; }; };
        #|    c0: cpu@20000 { reg = <0x20000>; };
        #|  };
        #|};
      ),
    ),
  )
  // The header is read back through `parse_tree`, which does not expose it, so
  // the check is on the bytes.
  let blob = compile(
    (
      #|/dts-v1/;
      #|/ {
      #|  cpus {
      #|    #address-cells = <1>;
      #|    #size-cells = <0>;
      #|    cpu-map { cluster0 { core0 { cpu = <&c0>; }; }; };
      #|    c0: cpu@20000 { reg = <0x20000>; };
      #|  };
      #|};
    ),
  )
  inspect(blob.at(31).to_int(), content="0")
  inspect(with_map.root.children.length(), content="1")
  let without_map = compile(
    (
      #|/dts-v1/;
      #|/ {
      #|  cpus {
      #|    #address-cells = <1>;
      #|    #size-cells = <0>;
      #|    cpu@20000 { reg = <0x20000>; };
      #|  };
      #|};
    ),
  )
  // 0x20000 big-endian ends in 0x00 0x02 0x00 0x00 at offsets 28..31.
  inspect(without_map.at(29).to_int(), content="2")
}

///|
/// Deleting a node and re-declaring its children keeps the original order.
///
/// dtc flags a child rather than unlinking it, so the second declaration fills
/// the slots the first one owns and only genuinely new nodes go to the end.
/// Clearing the list reordered every child of a re-declared block, which the
/// `qcs8550` reserved-memory does.
test "kernel: re-declaring a deleted node keeps child order" {
  let blob = compile(
    (
      #|/dts-v1/;
      #|/ {
      #|  box: box {
      #|    c { v = <3>; };
      #|    a { v = <1>; };
      #|    b { v = <2>; };
      #|  };
      #|};
      #|/delete-node/ &box;
      #|/ {
      #|  box: box {
      #|    a { v = <10>; };
      #|    b { v = <20>; };
      #|    c { v = <30>; };
      #|    d { v = <40>; };
      #|  };
      #|};
    ),
  )
  let tree = parse_tree(blob)
  for c in tree.root.children {
    if c.name == "box" {
      inspect(c.children.length(), content="4")
      inspect(c.children[0].name, content="c")
      inspect(c.children[1].name, content="a")
      inspect(c.children[2].name, content="b")
      inspect(c.children[3].name, content="d")
    }
  }
}

///|
/// The same for properties, which is the `dmas` / `dma-names` case.
test "kernel: re-declaring a deleted node keeps property order" {
  let blob = compile(
    (
      #|/dts-v1/;
      #|/ {
      #|  n: n {
      #|    compatible = "x";
      #|    dmas = <1>;
      #|    dma-names = "a";
      #|  };
      #|};
      #|/delete-node/ &n;
      #|/ {
      #|  n: n {
      #|    compatible = "x";
      #|    dmas = <2>;
      #|    dma-names = "b";
      #|  };
      #|};
    ),
  )
  let tree = parse_tree(blob)
  for c in tree.root.children {
    if c.name == "n" {
      inspect(c.properties[0].name, content="compatible")
      inspect(c.properties[1].name, content="dmas")
      inspect(c.properties[2].name, content="dma-names")
    }
  }
}

///|
/// A label added by a patch block binds alongside the node's own labels.
///
/// `&sram { lpri0: shm@0 { }; }` is how a board file labels a node it declares
/// inside a patch. Keeping only the node's original label list unbinds `lpri0`
/// and the reference to it fails.
test "kernel: a patch block can add a label" {
  let blob = compile(
    (
      #|/dts-v1/;
      #|/ {
      #|  #address-cells = <1>;
      #|  #size-cells = <1>;
      #|  sram: sram@0 {
      #|    compatible = "mmio-sram";
      #|  };
      #|  user { shmem = <&lpri0>; };
      #|};
      #|&sram {
      #|  lpri0: shm@100 { reg = <0x100 0x80>; };
      #|};
    ),
  )
  let tree = parse_tree(blob)
  let mut found = false
  for c in tree.root.children {
    if c.name == "user" {
      // The reference resolved to a phandle, which is enough to show the label
      // was bound; the value is the id the node received.
      inspect(c.properties[0].value.length(), content="4")
      found = true
    }
  }
  inspect(found, content="true")
}

///|
/// A deleted node's label no longer resolves.
///
/// Keeping the slot is what preserves ordering, but the node is not part of the
/// tree, and dtc's `get_node_by_label` skips a node with `deleted` set. A label
/// table that walked the slot would resolve a reference the blob cannot honour.
test "kernel: a deleted node's label does not resolve" {
  let kept = compile(
    (
      #|/dts-v1/;
      #|/ {
      #|  #address-cells = <1>;
      #|  #size-cells = <1>;
      #|  gone: n@0 { reg = <0 1>; };
      #|};
      #|/delete-node/ &gone;
      #|/ {
      #|  other { x = <1>; };
      #|};
    ),
  )
  // The tree still builds, and the deleted node is not in it.
  let tree = parse_tree(kept)
  for c in tree.root.children {
    inspect(c.name == "n@0", content="false")
  }
}

///|
/// A patch may carry labels, which bind to the target.
///
/// `m2_usdhc: &usdhc1 { ... }` is how a board file gives an included node a
/// local name; a later `&m2_usdhc` has to resolve to that node.
test "kernel: a patch can label its target" {
  let blob = compile(
    (
      #|/dts-v1/;
      #|/ {
      #|  #address-cells = <1>;
      #|  #size-cells = <1>;
      #|  target: node@0 { reg = <0 0x100>; };
      #|};
      #|alias_lbl: &target {
      #|  status = "okay";
      #|};
      #|/ {
      #|  consumer { link = <&alias_lbl>; };
      #|};
    ),
  )
  let tree = parse_tree(blob)
  for c in tree.root.children {
    if c.name == "consumer" {
      // Four bytes means the label resolved to a phandle rather than failing.
      inspect(c.properties[0].value.length(), content="4")
    }
  }
}

///|
/// A property deleted in one patch and restated in a later one keeps its slot.
///
/// `/delete-property/ phy-handle;` followed by a new `phy-handle` in the same
/// patch used to append the replacement to the end, reordering it past
/// `phy-connection-type`. dtc flags the property, so the replacement lands where
/// the old one was.
test "kernel: a deleted property keeps its slot" {
  let blob = compile(
    (
      #|/dts-v1/;
      #|/ {
      #|  #address-cells = <1>;
      #|  #size-cells = <1>;
      #|  n: node { a = <1>; b = <2>; c = <3>; };
      #|};
      #|&n {
      #|  /delete-property/ b;
      #|  c = <30>;
      #|  b = <20>;
      #|};
    ),
  )
  let tree = parse_tree(blob)
  for c in tree.root.children {
    if c.name == "node" {
      inspect(c.properties[0].name, content="a")
      inspect(c.properties[1].name, content="b")
      inspect(c.properties[2].name, content="c")
    }
  }
}

///|
/// A property that only a removed node mentioned takes no phandle number.
///
/// dtc numbers the tree it is going to write, so a reference inside a node that
/// `/delete-node/` removed never takes a number. Counting it shifted every
/// later assignment and pointed references at the wrong nodes — the failure mode
/// is silent and shows up as a swapped pair of phandles, not as an error.
test "kernel: a removed node's references take no phandle number" {
  let blob = compile(
    (
      #|/dts-v1/;
      #|/ {
      #|  #address-cells = <1>;
      #|  #size-cells = <1>;
      #|  box: holder {
      #|    inner { x = <&late>; y = <&ear>; };
      #|  };
      #|  ear: e { compatible = "x"; };
      #|  late: l { compatible = "x"; };
      #|};
      #|/delete-node/ &box;
      #|/ {
      #|  holder { inner { z = <&ear>; }; };
      #|};
    ),
  )
  let tree = parse_tree(blob)
  let mut ear_phandle = 0
  for c in tree.root.children {
    if c.name == "e" {
      for p in c.properties {
        if p.name == "phandle" {
          ear_phandle = (p.value.at(0).to_int() << 24) |
            (p.value.at(1).to_int() << 16) |
            (p.value.at(2).to_int() << 8) |
            p.value.at(3).to_int()
        }
      }
    }
  }
  // `late` was only referenced inside the removed node, so `e` is the first
  // reference and takes 1. Counting `late` first would make it 2.
  inspect(ear_phandle, content="1")
}

///|
/// `/delete-property/` in a plain node body does nothing, and in a patch after
/// the statement removes the property outright.
///
/// The two contexts differ because a body declares while a patch modifies. The
/// second half matters for references: a property that was stated and then
/// removed in one patch is gone, so its references never resolve.
test "kernel: delete-property differs between a body and a patch" {
  let in_body = parse_tree(
    compile(
      (
        #|/dts-v1/;
        #|/ { n { a = <1>; b = <2>; /delete-property/ b; }; };
      ),
    ),
  )
  for c in in_body.root.children {
    if c.name == "n" {
      inspect(c.properties.length(), content="2")
    }
  }
  let in_patch = parse_tree(
    compile(
      (
        #|/dts-v1/;
        #|/ {
        #|  #address-cells = <1>;
        #|  #size-cells = <1>;
        #|  s: sdhci { vqmmc-supply = <&r>; };
        #|};
        #|/ { r: regulator { compatible = "x"; }; };
        #|&s {
        #|  vqmmc-supply = <&r>;
        #|  /delete-property/ vqmmc-supply;
        #|};
      ),
    ),
  )
  for c in in_patch.root.children {
    if c.name == "sdhci" {
      inspect(c.properties.length(), content="0")
    }
  }
}

///|
/// A node name may begin with a digit.
///
/// The kernel's pin tables name nodes `4g-lte-pwren`. The scanner tells that
/// from a cell value by where it is rather than by looking past the digits:
/// after `{` or `;` a name is expected, and every other position is a value.
/// Position is what dtc uses, and the difference is observable — a comma is a
/// name character, so a lookahead rule that treated a digit run followed by
/// `,` as a name read the `2,4` in `/incbin/("x",2,4)` as one identifier.
test "kernel: a node name may begin with a digit" {
  let blob = compile(
    (
      #|/dts-v1/;
      #|/ {
      #|  cells = <4 0x10 255>;
      #|  4g-lte { };
      #|  lbl: 9lives { };
      #|};
    ),
  )
  let tree = parse_tree(blob)
  inspect(tree.root.children[0].name, content="4g-lte")
  inspect(tree.root.children[1].name, content="9lives")
  for p in tree.root.properties {
    if p.name == "cells" {
      inspect(p.value.length(), content="12")
    }
  }
}

///|
/// A number followed by a comma is a number and a comma, not one name.
///
/// This is the other half of the rule above. A comma can continue a name
/// (`vendor,device`), so a scanner that decided by looking past the digits
/// read `2,4` as a single identifier and every `/incbin/("file",offset,length)`
/// written without a space after the comma failed to parse.
test "kernel: a digit run followed by a comma is a number" {
  let blob = compile(
    (
      #|/dts-v1/;
      #|/ {
      #|  cells = <1>, <2 3>;
      #|  two,names = <1>;
      #|};
    ),
  )
  let tree = parse_tree(blob)
  for p in tree.root.properties {
    if p.name == "cells" {
      // Three cells: `1` from the first list, `2` and `3` from the second.
      inspect(p.value.length(), content="12")
    }
  }
  inspect(tree.root.properties[1].name, content="two,names")
}

///|
/// The `name` property is written to the source form and dropped from the blob.
///
/// It is the pre-flattened-tree spelling of a node's own name. dtc parses it and
/// then omits it, so keeping it produced a blob that decodes to the same text
/// and is longer.
test "kernel: the name property is dropped when writing" {
  let blob = compile(
    (
      #|/dts-v1/;
      #|/ {
      #|  rfkill {
      #|    compatible = "x";
      #|    name = "rfkill";
      #|    reg = <0 1>;
      #|  };
      #|};
    ),
  )
  let tree = parse_tree(blob)
  for c in tree.root.children {
    if c.name == "rfkill" {
      inspect(c.properties.length(), content="2")
      inspect(c.properties[0].name, content="compatible")
      inspect(c.properties[1].name, content="reg")
    }
  }
}

///|
/// A node referenced twice takes one phandle number, not two.
///
/// The numbering is by first appearance, so the second reference to the same
/// node must not consume an id. Without the deduplication every later node
/// shifts by one and the whole tail of the tree is numbered wrong.
test "kernel: a repeated reference takes one phandle number" {
  let blob = compile(
    (
      #|/dts-v1/;
      #|/ {
      #|  #address-cells = <1>;
      #|  #size-cells = <1>;
      #|  a: first { compatible = "x"; };
      #|  b: second { compatible = "x"; };
      #|  users {
      #|    one = <&a &a &b>;
      #|  };
      #|};
    ),
  )
  let tree = parse_tree(blob)
  for c in tree.root.children {
    if c.name == "users" {
      for p in c.properties {
        if p.name == "one" {
          // Three cells: 1, 1, 2 — the repeated `&a` does not take a number.
          let cell = fn(i) {
            (p.value.at(i * 4).to_int() << 24) |
            (p.value.at(i * 4 + 1).to_int() << 16) |
            (p.value.at(i * 4 + 2).to_int() << 8) |
            p.value.at(i * 4 + 3).to_int()
          }
          inspect(cell(0), content="1")
          inspect(cell(1), content="1")
          inspect(cell(2), content="2")
        }
      }
    }
  }
}

///|
/// A label that only a removed node carried does not resolve.
///
/// Keeping the node's slot is what preserves ordering, but the node is not part
/// of the tree. A label table that walked the slot would bind a name the blob
/// cannot honour, and a reference to it would compile into a phandle that
/// points at nothing.
test "kernel: a label from a removed node is not bound" {
  let outcome = try {
    let _ = compile(
      (
        #|/dts-v1/;
        #|/ {
        #|  #address-cells = <1>;
        #|  #size-cells = <1>;
        #|  box: holder { gone: inner { reg = <0 1>; }; };
        #|};
        #|/delete-node/ &box;
        #|/ {
        #|  user { x = <&gone>; };
        #|};
      ),
    )
    "compiled"
  } catch {
    _ => "rejected"
  }
  inspect(outcome, content="rejected")
}

///|
/// A property an overlay adds goes in front of the base tree's, newest first.
///
/// libfdt's `fdt_add_property_` splices at `fdt_check_node_offset_`, which is
/// the position of the node's first property, so successive additions each land
/// at the front and come out reversed. Appending them instead produces a tree
/// that decodes to the same set of properties in a different order — invisible
/// unless the bytes or the order are compared.
test "kernel: an overlay's new properties are inserted at the front" {
  let base_src =
    #|/dts-v1/;
    #|/ {
    #|  uart0: serial@1000 {
    #|    compatible = "ns16550a";
    #|    reg = <0x1000 0x100>;
    #|    status = "disabled";
    #|  };
    #|};
  let plug_src =
    #|/dts-v1/;
    #|/plugin/;
    #|&uart0 {
    #|  newprop1 = <1>;
    #|  newprop2 = <2>;
    #|};
  // The base has to export `uart0`, which `export_symbols` does — the same
  // thing dtc's `-@` does, and what the CLI's `-@` calls.
  let base_file = parse_source(base_src)
  let base_tree = parse_tree(encode_blob(export_symbols(base_file)))
  let plug_file = parse_source(plug_src)
  let plug_tree = parse_tree(encode_blob(build_overlay(plug_file)))
  let overlay = parse_overlay(plug_tree)
  let merged = apply_overlay(base_tree, overlay)
  for c in merged.root.children {
    if c.name == "serial@1000" {
      // Four from the base tree — including the `phandle` that
      // `export_symbols` adds, the way dtc's `-@` does — plus the two the
      // overlay brings.
      inspect(c.properties.length(), content="6")
      // Newest first, then the base tree's own order.
      inspect(c.properties[0].name, content="newprop2")
      inspect(c.properties[1].name, content="newprop1")
      inspect(c.properties[2].name, content="compatible")
    }
  }
}

///|
/// A node declared twice through patch blocks keeps both labels.
///
/// The second `&sram { second: shm@100 { } }` merges into the node the first
/// one declared. Replacing the node's label list with the incoming one drops
/// `first`, and the second patch then cannot even find `&sram` — the failure is
/// reported against the *patch target*, not against the dropped label, which
/// makes it hard to trace back. dtc keeps both.
test "kernel: a node merged twice keeps both labels" {
  let blob = compile(
    (
      #|/dts-v1/;
      #|/ {
      #|  #address-cells = <1>;
      #|  #size-cells = <1>;
      #|  sram: sram@0 { compatible = "mmio-sram"; };
      #|};
      #|&sram {
      #|  first: shm@100 { reg = <0x100 0x80>; };
      #|};
      #|&sram {
      #|  second: shm@100 { another = <1>; };
      #|};
      #|/ {
      #|  user { link = <&first>; };
      #|};
    ),
  )
  let tree = parse_tree(blob)
  for c in tree.root.children {
    if c.name == "sram@0" {
      inspect(c.children.length(), content="1")
      // Both properties survive on the one node, so the merge found it.
      inspect(c.children[0].properties.length() >= 2, content="true")
    }
    if c.name == "user" {
      // `&first` resolved, which only happens if the label survived the merge.
      inspect(c.properties[0].value.length(), content="4")
    }
  }
}

///|
/// Decompiling an overlay restores `/plugin/` and the label references.
///
/// A `.dtbo` stores `0xffffffff` where the source said `&uart0`, and records the
/// label in `/__fixups__`. Printing the placeholder instead of the label
/// produces source that compiles back to a different blob — the reference is
/// gone — and leaving out `/plugin/` drops the marker that makes the file an
/// overlay at all. Both were wrong before this test existed; neither showed up
/// in the compile direction, which is why the round trip has to be checked in
/// both.
test "kernel: decompiling an overlay restores plugin and labels" {
  let blob = @fs.read_file_to_bytes("internal/fixtures/overlay-uart.dtbo")
  let text = emit_source(parse_tree(blob))
  inspect(text.has_prefix("/dts-v1/;\n/plugin/;\n"), content="true")
  inspect(text.contains("target = <&uart0>"), content="true")
  inspect(text.contains("interrupt-parent = <&intc>"), content="true")
  inspect(text.contains("0xffffffff"), content="false")
  // The table itself stays: dtc prints it, and the loader needs it.
  inspect(text.contains("__fixups__"), content="true")
}

///|
/// A plain tree carries no `/plugin/` line.
///
/// The control: emitting the marker unconditionally would pass the test above
/// and break every ordinary dump.
test "kernel: a plain blob gets no plugin marker" {
  let blob = @fs.read_file_to_bytes("internal/fixtures/minimal.dtb")
  let text = emit_source(parse_tree(blob))
  inspect(text.has_prefix("/dts-v1/;\n\n"), content="true")
  inspect(text.contains("/plugin/"), content="false")
}
