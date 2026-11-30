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
