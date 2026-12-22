# dtbscope

Device tree compiler and inspector in pure MoonBit.

Reads and writes the flattened device tree blob format that firmware hands to
the kernel at boot. No `dtc` binary, no C toolchain, no host operating system
assumptions: the same code compiles to Wasm and to native, so a device tree can
be inspected in a browser as easily as in a build script.

## Why

Every ARM and RISC-V board in production describes its hardware in a device
tree, and the only tool that compiles one is `dtc`, a C program that has to be
built and installed before it can run. That is fine on a Linux build host and
awkward everywhere else: a Mac developer cannot read a `.dtb` pulled off a
board, a CI runner has to `apt-get` a native package to check that an overlay
applies cleanly, and a browser cannot do either.

MoonBit compiles to both Wasm and native from one source, which is the property
this project is built around.

## Status

Working end to end. Compiles DTS to DTB, reads DTB back, generates and applies
overlays. Every fixture is byte-identical to what dtc produces for the same
source.

| Capability | Status |
|---|---|
| Blob header: version 17, and version 16 read (earlier layouts refused) | done |
| Block tiling and alignment validation | done |
| Bounds-checked primitive reads | done |
| Struct block walk (nodes, properties) | done |
| Strings block lookup | done |
| Nesting limit | done |
| DTS lexer: identifiers, strings, numbers, comments, cpp markers | done |
| Expressions `( ... )`: full C operator set and precedence | done |
| `/include/` with cycle detection and relative paths | done |
| `/bits/ 8`, `/bits/ 16`, `/bits/ 64` | done |
| `/incbin/("file")`, `/incbin/("file", offset, length)` | done |
| `/delete-node/`, `/delete-property/` | done |
| `/omit-if-no-ref/` | done |
| Top-level `&label { }` patches, multiple root blocks | done |
| DTS parser: nodes, properties, typed values | done |
| Labels, `&label` and `&{/path}` references | done |
| `/bits/`, `/memreserve/`, `/plugin/` | done |
| DTB writer | done |
| Reference resolution, phandle numbering | done |
| Overlay generation, `__fixups__` | done |
| Overlay application, merge semantics | done |
| CLI: dump, decompile, compile, plugin compile, apply | done |
| Structural checks over a blob (`--check`) | done |
| Single-node query by path or label (`--query`) | done |
| Source emitter, byte-identical to dtc's dump | done |
| Browser demo (JavaScript backend) | done |
| DTS emitter (tree back to readable source) | done |
| `/incbin/`, with offset and length | done |
| C preprocessor and macros (`#include`, `#define`) | out of scope |

### Verified against dtc

Every blob this module writes is compared byte for byte with dtc's output for
the same source. Nine fixtures:

| Fixture | Size | Nodes | What it covers |
|---|---|---|---|
| `minimal` | 357 B | 3 | flat tree, strings and cells |
| `nested` | 1 086 B | 9 | CPU subtree, phandle, multi-line `reg`, empty `ranges` |
| `overlay-base` | 657 B | 5 | base tree built with `-@`: `__symbols__`, a phandle |
| `overlay-labels` | 403 B | 4 | three labels on one node, label order on the way back out |
| `overlay-uart` | 381 B | 4 | `/plugin/` patches, `__fixups__` |
| `language` | 249 B | 3 | composes nine constructs at once: include, patch, delete-property, delete-node by reference, expression, label, unit address, boolean, text |
| `realview-pb1176` | 9 983 B | 69 | ARM board from the Linux tree: aliases, dma-ranges, 14 phandles |
| `merge-delete` | 523 B | 6 | the two `/delete-node/` forms and the merge rules they depend on |
| `incbin` | 326 B | 1 | `/incbin/` whole-file and sliced, an offset at end of file, and a byte string spelling the same bytes |

The other direction is checked the same way: `emit_source` on a blob produces
the text `dtc -I dtb -O dts` prints, byte for byte. That includes the 559-line
dump of the RealView board, which has every value shape the fixtures contain.
The output is kept in `internal/fixtures/realview-pb1176.expected.dts`.

The RealView fixture is the one that matters. It is where the phandle
numbering rule surfaced: the two hand-written fixtures agree with dtc under
both orderings this project tried, and only a tree with fourteen references
tells them apart.

### Against the kernel's own board files

Hand-written fixtures are small and tidy, which is exactly what a real board
file is not. The stronger test is the kernel tree: each `.dts` under
`arch/arm64/boot/dts` is run through `cpp`, then through both compilers, and the
two blobs are compared byte for byte.

All **2 737** board files under `arch/arm64/boot/dts` (1 117) and
`arch/arm/boot/dts` (1 620) that `cpp` and `dtc` can build produce a blob
identical to dtc's; one file on arm includes a header from `arch/riscv`,
which the partial checkout does not carry. The first run passed 49; every
other failure was a construct the kernel uses and this library did not accept:

| Construct | What went wrong |
|---|---|
| a repeated `/dts-v1/` | every `.dtsi` repeats it, and `cpp` leaves them all in |
| `&{label/path}` | parsed as an absolute path, so it named nothing |
| `('F' - 'A')` | character literals were not lexed at all |
| `boot_cpuid_phys` | written as 0 instead of the first CPU's `reg` |
| delete then re-declare | child and property order came out in the new order |
| a label added by a patch | `&sram { lbl: x { }; }` silently dropped `lbl` |
| a labelled patch | `m2_usdhc: &usdhc1 { }` was not parsed at all |
| string table suffixes | a blob 48 bytes larger than dtc's for the same source |
| delete then restate a property | `/delete-property/` unlinked instead of flagging, so the replacement moved to the end |
| a reference in a removed node | still took a phandle number, so two nodes exchanged values |
| `/delete-property/` in one body | removed in a plain body, where dtc ignores it |
| `4g-lte-pwren` | the scanner read the leading digits as a number |
| `name = "rfkill"` | kept in the blob where dtc omits it |
| `/bits/ 8 <(-13)>` | an expression inside a `/bits/` array was not parsed |
| `/bits/ 64 <(-2)>` | the mask went through a 32-bit `Int` and lost the high half |
| `&{label/path} { }` | a braced self-patch target was taken literally |

The last one is worth naming because it is invisible in the output: `cache-size`
can be served by the tail of `i-cache-size`, and not doing so produces a blob
that decodes to the same text and is a different size. It only shows up in a
byte comparison, which is why the comparison is byte-for-byte and not a
round-trip through `dtc -O dts`.

### Size

| Part | Lines |
|---|---|
| Library | 9 187 |
| Tests (`*_wbtest.mbt`) | 5 714 |
| CLI and browser entry points | 607 |

226 tests. `moon check --deny-warn` and `moon fmt --check` are clean.

## Performance

Measured on an M-series Mac, Node 22, JavaScript backend, after warm-up:

| Operation | Time |
|---|---|
| Parse and render a 9 983-byte blob (69 nodes) | 0.24 ms |
| Throughput | ~4 300 parses/s |
| Compile the same source from the CLI, process start included | 20–60 ms |

Speed was never the constraint: a device tree is read once at boot and is a
few kilobytes. The number matters only as a ceiling, and the ceiling is far
above anything a boot path needs.

## Quick start

```sh
moon test
```

Encode a source file and compare it with dtc:

```sh
moon run cmd/main -- internal/fixtures/nested.dts -o /tmp/out.dtb
dtc -q -I dts -O dtb -o /tmp/dtc.dtb internal/fixtures/nested.dts
cmp /tmp/out.dtb /tmp/dtc.dtb
```

And back:

```sh
moon run cmd/main -- /tmp/out.dtb -D > /tmp/round.dts
dtc -q -I dtb -O dts -o /tmp/dtc.dts /tmp/out.dtb
diff /tmp/round.dts /tmp/dtc.dts
```

Nine fixtures. `minimal.dtb` is a flat board tree; `nested.dtb` has a CPU
subtree, an interrupt controller with a phandle and a `ranges` property that
encodes to nothing; `overlay-base` and `overlay-labels` are the two built with
`-@`, so they carry `__symbols__` — this project's `-@`, byte-identical to
dtc's; `overlay-uart` is the plugin that patches the
first; `language` composes nine constructs at once; `merge-delete` pins the two
`/delete-node/` forms and the merge rules behind them; `incbin` embeds a file
whole, embeds a slice of it and asks for a range past its end; `realview-pb1176`
is the ARM RealView PB1176 from the Linux tree, 69 nodes with aliases,
dma-ranges and 14 phandles. Every one is compared byte for byte against dtc in
the compile direction, and against `dtc -I dtb -O dts` in the other.

The RealView source is stored in its preprocessed form. The file in the kernel
tree begins with `#include`, and cpp has to run before either tool sees it;
keeping the post-cpp text means the comparison does not depend on which header
revisions the machine has.

Fixtures live in `internal/fixtures` as DTS sources plus the DTB that
`dtc 1.8.1` produced from them. The blob is checked in so the tests do not need
dtc; `tools/gen-fixtures.sh` regenerates it, and `tools/gen-fixtures.sh --check`
verifies it still matches, which is what CI runs.

## Layout

| File | Contents |
|---|---|
| `dtbscope.mbt` | Error type, cursor, hex formatting |
| `reader.mbt` | Bounds-checked reads of the primitive types |
| `header.mbt` | Blob header parse and validation |
| `struct_block.mbt` | Token walk, node tree, structural warnings |
| `dts_token.mbt` | Token kinds, spans, scanner state |
| `dts_lex.mbt` | Character rules and token scanning |
| `dts_parse.mbt` | Source grammar, value parsing, source tree |
| `dts_emit.mbt` | Tree back to source, byte-identical to dtc's dump |
| `dump.mbt` | Flat tree reading, shared by the CLI and the browser module |
| `phandle.mbt` | Label table, phandle numbering, reference rewrite |
| `dtb_write.mbt` | Blob encoder |
| `cmd/main/` | Command line front end |
| `overlay.mbt` | Overlay generation, fixups, application |
| `wasm/` | JavaScript entry points for the browser demo |
| `web/` | Demo page, built into `web/dist` by `tools/build-web.sh` |
| `tools/gen-fixtures.sh` | Fixture regeneration |
| `internal/fixtures/` | DTS sources and their compiled DTBs |

## Checking a blob you did not build

`dtc`'s checker runs during parsing, so it needs the source. When all you have
is a `.dtb` read back off a board, that source is usually somewhere else — a
different revision, or not on the machine at all. `--check` runs the same rules
against the blob:

```sh
moon run cmd/main -- board.dtb --check
```

```text
Warning (simple_bus_reg): /soc/interrupt-controller@10120000: simple-bus unit address format error, expected "10121000"
Warning (avoid_unnecessary_addr_size): /bridge: unnecessary #address-cells/#size-cells without "ranges", "dma-ranges" or child "reg" or "ranges" property
0 error(s), 2 warning(s)
```

The exit code is 1 when any finding is an error and 0 otherwise, so it drops
into a CI step without a wrapper. A `.dtbo` is checked with `--plugin`, which
skips the rules that need the base tree to mean anything.

Sixteen rules are implemented, and each one was read off dtc 1.8.1 by building
a blob that violates it and recording what dtc printed. That process corrected
three implementations that looked right:

- `#address-cells` does not inherit up the tree. A node that omits it falls
  back to the default 2/1, so a `reg` between a `soc` that declares 1/1 and a
  device under it is measured against 2/1, not against the `soc`. Walking up
  until a declaration is found is the intuitive reading and the wrong one.
- The node-name and property-name character sets differ. `@` is legal in a node
  name and not in a property name; `#`, `?` and `*` are the other way round.
  One set for both reports every `#address-cells` in the tree.
- `avoid_unnecessary_addr_size` needs *both* `#address-cells` and
  `#size-cells`. Declaring one is not the defect.

The rules are `duplicate_node_names`, `duplicate_property_names`,
`node_name_chars`, `property_name_chars`, `node_name_not_empty`,
`node_name_vs_property_name`, `unit_address_vs_reg`, `unit_address_format`,
`unique_unit_address`, `reg_format`, `ranges_format`, `avoid_default_addr_size`,
`avoid_unnecessary_addr_size`, `simple_bus_reg`, `explicit_phandles` and
`alias_paths`.

What is *not* reported, deliberately: a dangling phandle. dtc's
`phandle_references` error is raised while resolving a source label, and a blob
holds no marker for one — a reference is a cell like any other. A checker that
guessed from property names would have to know every binding's phandle-shaped
properties, and the two guesses that were tried (`clocks`'s every cell,
`*-gpios` by suffix) reported specifier arguments and GPIO counts as broken
references on ordinary board files. The real check is during resolution, where
the reference still exists; a source with `interrupt-parent = <&nope>` fails
there. Overlays are full of `0xffffffff` on purpose, and reporting it flags
every `.dtbo` and no real defect.

## Querying one node

A board file is several hundred lines and the question is almost always about
one node, so printing the tree and grepping is the shape a caller reaches for.
`--query` answers it directly, by path or by a label the base tree exported:

```sh
moon run cmd/main -- board.dtb --query '/soc/serial@1010c000'
```

```text
/soc/serial@1010c000
  compatible = "arm,pl011", "arm,primecell"
  reg = <269533184 4096>
  interrupt-parent = <8>
  interrupts = <0 18 4>
  clocks = <1 10>
  clock-names = "uartclk", "apb_pclk"
```

Children are listed by path rather than expanded, so the answer stays short
enough to read; ask for one of the printed paths to go deeper. A path beginning
with `&` is resolved through `/__symbols__`, which is what a tree built with
`dtc -@` carries.

## Overlays

An overlay patches a base tree it cannot see. A reference in one is written as
the reserved word `0xffffffff` and recorded in `__fixups__` as the node,
property and byte offset to patch; the loader reads the base tree's
`__symbols__` to turn the label into a path, then writes the base tree's
phandle into that word.

```sh
# Compile a plugin source to a .dtbo
moon run cmd/main -- board-overlay.dts --plugin -o board.dtbo

# Apply it to a base blob and write the merged result
moon run cmd/main -- board.dtbo -b board.dtb -o merged.dtb
```

The base tree has to be built with symbols (`-@`), because that is where the
labels are. Application merges rather than replaces: a fragment that sets one
property on a node keeps the base tree's other properties on it.

```sh
# Build a base tree an overlay can patch: labels go into __symbols__
moon run cmd/main -- board.dts -@ -o board.dtb
```

`-@` is dtc's flag, with dtc's semantics: every label becomes an entry in
`/__symbols__`, and every node it names also gets a `phandle`. Phandles are
handed out in two passes — first to nodes some property refers to, in the order
those references appear, then to the rest of the labelled nodes in tree order.
The second pass is what makes a purely passive base tree patchable. It is off
by default because the extra node changes the bytes, so a plain build stays
identical to `dtc` without the flag.

## Browser demo

```sh
./tools/build-web.sh
python3 -m http.server -d web/dist 8000
```

`web/dist` is a static directory. The page imports the MoonBit JavaScript
module directly, and `Bytes` maps to `Uint8Array` on both sides, so a dropped
file goes into the parser with no marshalling.

The JavaScript backend is used rather than wasm-gc because wasm-gc values are
GC-managed references: calling into that module from a page needs a glue layer
this project does not ship, while the JS backend emits a module a page imports
directly.

## Scope

The C preprocessor is out of scope. Kernel device tree sources use `#include`
and macros, and the kernel's own build runs `cpp` before `dtc`; this library
expects the same, so the input it takes is what `cpp` produced rather than the
file as it sits in the tree.

That is the only exclusion. Everything else in the DTS grammar is implemented,
including `/include/` and `/incbin/`, which are the two directives a
preprocessor is *not* involved in: dtc reads both itself, so a source that uses
them is this library's input rather than something that has to be expanded
beforehand. Both resolve their paths relative to the file that wrote the
directive, which is what dtc does — not relative to the top-level file and not
relative to the working directory. For `/include/` cycles are detected and
nesting is capped at 32 levels; for `/incbin/` the file's bytes go straight
into the value, and the offset and length arguments select a slice drawn the
same way dtc draws it, including a negative length in parentheses meaning "to
end of file" and an offset past the end yielding nothing.

`/incbin/` is the one construct whose output depends on data the source does
not contain, so the parser takes a file reader from its caller instead of
reading the file system itself. The CLI passes one; a browser page has no file
system and gets a named error rather than an empty value. Everything else in
the grammar is self-contained:

| Feature | Behaviour |
|---|---|
| `( expr )` | C operators and precedence, evaluated at parse time |
| `/include/ "file"` | spliced in, relative to the including file, cycles refused |
| `/incbin/ "..."` | read as bytes, relative to the file the directive is in |
| `/delete-node/ &label;` | top-level form: names a node from anywhere, resolved against the finished tree |
| `/delete-node/ name;` | in-body form: removes the sibling already merged, not one declared later |
| `/delete-property/ name;` | removes a property inside a patch body |
| `/omit-if-no-ref/` | drops the node when nothing refers to it |
| `&label { }` after the root | patches the tree just read |
| several `/ { };` blocks | merged into one root, which is what an include produces |

The one thing these have in common is that dtc implements each of them and cpp
implements none. A source that needs none of them is also accepted, so dropping
an unsupported construct never silently changes what the rest of the file
means.

### The two forms of `/delete-node/`

They are separate constructs with separate rules, and the difference is not
cosmetic.

`/delete-node/ &label;` or `/delete-node/ &{/path};` names a node from anywhere
in the file. The label table is built first, so the directive may appear before
the node it names. An unknown target is an error.

`/delete-node/ name;` sits inside a node body and names a **sibling of that
body**. It is applied while the body is merged, so it reaches a sibling already
merged and nothing else:

```dts
soc {
    a@1 { };                    // merged first
    /delete-node/ b@2;          // nothing named b@2 yet: no-op
    b@2 { };                    // survives
};
```

Four rules follow from that, and each is easy to get wrong by tidying the
implementation:

- A node deleted and then re-declared keeps the properties it had before,
  because deletion flags the node rather than unlinking it and the
  re-declaration merges into the same one.
- A marker for a name that was never declared is a silent no-op.
- A property may not follow a subnode in the same body, but a marker may.
- One body cannot declare a node and then mark it: dtc's duplicate check scans
  the child list with an asymmetry that makes exactly this combination an
  error, while the same two lines in the other order are fine.

All four are covered by tests whose expected behaviour was read off dtc 1.8.1
on the same source rather than inferred from the grammar.

## Acknowledgements

The format is specified in the
[Devicetree Specification](https://www.devicetree.org/specifications/), v0.4.
Behaviour is compared against `dtc` from
[dgibson/dtc](https://github.com/dgibson/dtc), which is used only to produce
fixtures and to check output; no dtc code is part of this module.

## License

This project is licensed under Apache-2.0; see [LICENSE](LICENSE).

It also ships one file derived from the Linux kernel, and that file keeps its
upstream license:

| File | Origin | License |
| --- | --- | --- |
| `internal/fixtures/realview-pb1176.pre.dts` | `arm-realview-pb1176.dts` from the Linux tree | MIT, Copyright 2014 Linaro Ltd |
| `internal/fixtures/realview-pb1176.dtb` | compiled from the above | MIT, same copyright |
| `internal/fixtures/realview-pb1176.expected.dts` | `dtc -I dtb -O dts` of the above | MIT, same copyright |

The full MIT text is in [LICENSES/MIT.txt](LICENSES/MIT.txt), and
[NOTICE](NOTICE) records what each derived file is and how it was produced.
The two headers the upstream source includes (`dt-bindings/interrupt-controller/irq.h`
and `dt-bindings/gpio/gpio.h`) are dual-licensed `GPL-2.0 OR MIT` and
`GPL-2.0 OR BSD-2-Clause`; this project takes the permissive option of each and
contains no GPL-2.0 code.

Files that cannot carry a comment — the blob and the exact expected dump — are
covered by [REUSE.toml](REUSE.toml), the same convention the kernel uses.

Every other fixture in `internal/fixtures` was written for this project.