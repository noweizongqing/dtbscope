// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 韦宗庆

// Argument-parsing tests.
//
// `--plugin` means two different things depending on what else is on the
// command line: as a compilation target it selects the `.dtbo` writer, and as
// an input to `--check` it tells the checker to skip the rules that need a base
// tree. An earlier version refused it whenever `--check` was absent, which
// broke `--plugin -o out.dtbo` — the flag's original and most common use. These
// tests pin all four combinations so that cannot come back.

///|
/// Parses a command line, or returns the failure message.
fn args_of(line : String) -> String {
  let parts : Array[String] = []
  let mut start = 0
  for i in 0..<line.length() {
    if line.get_char(i).unwrap() == ' ' {
      if i > start {
        parts.push(line[start:i].to_owned())
      }
      start = i + 1
    }
  }
  if start < line.length() {
    parts.push(line[start:].to_owned())
  }
  let mode = parse_args(parts) catch { e => return "error: \{e}" }
  match mode {
    Check(path~, overlay~) => "check \{path} overlay=\{overlay}"
    Query(path~, node~) => "query \{path} \{node}"
    CompileOverlay(input~, output~) => "plugin \{input} -> \{output}"
    Compile(input~, output~, symbols~) =>
      "compile \{input} -> \{output} symbols=\{symbols}"
    Apply(base~, overlay~, output~) => "apply \{base} \{overlay} -> \{output}"
    Dump(path) => "dump \{path}"
    Decompile(path) => "decompile \{path}"
    Help => "help"
    Version => "version"
  }
}

///|
/// `--plugin` with `-o` compiles a `.dtbo`, which is what the flag was added
/// for.
test "cli: --plugin with -o compiles a plugin" {
  inspect(
    args_of("board.dts --plugin -o board.dtbo"),
    content="plugin board.dts -> board.dtbo",
  )
  inspect(
    args_of("--plugin board.dts -o board.dtbo"),
    content="plugin board.dts -> board.dtbo",
  )
}

///|
/// `--plugin` with `-c` checks an overlay, skipping the base-tree rules.
test "cli: --plugin with -c checks in overlay mode" {
  inspect(
    args_of("board.dtbo -c --plugin"),
    content="check board.dtbo overlay=true",
  )
  inspect(
    args_of("board.dtbo --check"),
    content="check board.dtbo overlay=false",
  )
}

///|
/// `--plugin` alone is refused rather than silently dropped.
///
/// Without `-o` there is no `.dtbo` to write and without `-c` there is no tree
/// to interpret, so a caller who wrote it by itself meant one of the two and
/// got neither.
test "cli: --plugin on its own is refused" {
  let out = args_of("board.dts --plugin")
  inspect(out.has_prefix("error:"), content="true")
  inspect(out.contains("--plugin"), content="true")
}

///|
/// The modes that do not involve `.dtbo` still parse.
test "cli: the other modes still parse" {
  inspect(args_of("a.dtb -d"), content="dump a.dtb")
  inspect(args_of("a.dtb -D"), content="decompile a.dtb")
  inspect(args_of("a.dtb -q /soc"), content="query a.dtb /soc")
  inspect(
    args_of("a.dts -o a.dtb"),
    content="compile a.dts -> a.dtb symbols=false",
  )
  inspect(
    args_of("a.dts -o a.dtb -@"),
    content="compile a.dts -> a.dtb symbols=true",
  )
  inspect(
    args_of("o.dtbo -b base.dtb -o m.dtb"),
    content="apply base.dtb o.dtbo -> m.dtb",
  )
  inspect(args_of("--version"), content="version")
}

///|
/// A path under a directory called `dtbscope` is an argument, not the program.
///
/// The check used to ask whether the whole string contained "dtbscope", which
/// is true of every file in this repository — so running the CLI from a
/// checkout with a relative path made it discard its own input and report "no
/// input file". Only the last segment can name the program, so only that is
/// consulted.
test "cli: a path under a directory named dtbscope is an argument" {
  inspect(
    is_program_name("/Users/someone/dtbscope/internal/fixtures/minimal.dts"),
    content="false",
  )
  inspect(is_program_name("internal/fixtures/minimal.dts"), content="false")
  inspect(is_program_name("/x/y/dtbscope"), content="true")
  inspect(is_program_name("dtbscope"), content="true")
  inspect(is_program_name("main.exe"), content="true")
  inspect(is_program_name("main.js"), content="true")
  inspect(is_program_name("node"), content="true")
}
