// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 韦宗庆

// dtbscope — command line front end.
//
// The CLI stays thin: it reads bytes or text, calls the library, and writes
// the result. Every rule about what a device tree may contain lives in the
// library package, so the same checks apply to a browser build that calls the
// library directly.

///|
/// What the command line asked for.
enum Mode {
  /// Decode a blob and print the tree.
  Dump(String)
  /// Decode a blob and print it as device tree source.
  Decompile(String)
  /// Compile a source file to a blob.
  ///
  /// `symbols` is dtc's `-@`: export every label into a `/__symbols__` node so
  /// that an overlay written later can name these nodes by label. Off by
  /// default because the node changes the bytes, and a blob built without it
  /// has to stay comparable to `dtc` without the flag.
  Compile(input~ : String, output~ : String, symbols~ : Bool)
  /// Compile with `/plugin/` handling, producing a .dtbo.
  CompileOverlay(input~ : String, output~ : String)
  /// Apply an overlay to a base tree and write the merged blob.
  Apply(base~ : String, overlay~ : String, output~ : String)
  /// Run the structural checks and report what they found.
  Check(path~ : String, overlay~ : Bool)
  /// Print one node's properties instead of the whole tree.
  Query(path~ : String, node~ : String)
  /// Print usage.
  Help
  /// Print the version.
  Version
}

///|
/// Parses arguments.
///
/// Hand-rolled rather than pulled from a library: the option set is four
/// flags, and a dependency for that would be larger than the CLI.
fn parse_args(args : Array[String]) -> Mode raise {
  let mut input : String? = None
  let mut output : String? = None
  let mut dump = false
  let mut plugin = false
  let mut decompile = false
  let mut check = false
  let mut symbols = false
  let mut node : String? = None
  let mut base : String? = None
  let mut i = 0
  while i < args.length() {
    let arg = args[i]
    if arg == "-h" || arg == "--help" {
      return Help
    } else if arg == "-V" || arg == "--version" {
      return Version
    } else if arg == "-o" || arg == "--output" {
      i = i + 1
      if i >= args.length() {
        raise Failure("-o needs a path")
      }
      output = Some(args[i])
    } else if arg == "-d" || arg == "--dump" {
      dump = true
    } else if arg == "-D" || arg == "--decompile" {
      decompile = true
    } else if arg == "--plugin" {
      plugin = true
    } else if arg == "-@" || arg == "--symbols" {
      symbols = true
    } else if arg == "-c" || arg == "--check" {
      check = true
    } else if arg == "-q" || arg == "--query" {
      i = i + 1
      if i >= args.length() {
        raise Failure("--query needs a node path")
      }
      node = Some(args[i])
    } else if arg == "-b" || arg == "--base" {
      i = i + 1
      if i >= args.length() {
        raise Failure("-b needs a path")
      }
      base = Some(args[i])
    } else if arg.has_prefix("-") && arg != "-" {
      raise Failure("unknown option \{arg}")
    } else if input is None {
      input = Some(arg)
    } else {
      raise Failure("more than one input file")
    }
    i = i + 1
  }
  match input {
    None => raise Failure("no input file")
    Some(path) =>
      if check {
        Check(path~, overlay=plugin)
      } else if plugin && output is None {
        // `--plugin` is meaningful in two modes: as a compilation target it
        // selects the .dtbo writer (below, with `-o`), and as an input it tells
        // the checker to skip rules that need a base tree. With neither `-o`
        // nor `-c` there is nothing to apply it to, and dropping it silently
        // would compile a plain blob for a plugin source.
        raise Failure(
          "--plugin needs -o to compile a .dtbo, or -c to check one",
        )
      } else if node is Some(node_path) {
        Query(path~, node=node_path)
      } else if dump {
        Dump(path)
      } else if decompile {
        Decompile(path)
      } else {
        match (output, base) {
          (Some(out), Some(base_path)) =>
            Apply(base=base_path, overlay=path, output=out)
          (Some(out), None) =>
            if plugin {
              CompileOverlay(input=path, output=out)
            } else {
              Compile(input=path, output=out, symbols~)
            }
          (None, _) =>
            raise Failure("compiling needs -o <path>; use -d to dump instead")
        }
      }
  }
}

///|
/// Runs the requested mode and reports the error, if any, on stderr.
fn main {
  let args = @env.args()
  let rest = drop_program_entries(args)
  let mode = parse_args(rest) catch {
    e => {
      report("\{e}")
      report(usage())
      @env.exit(1)
    }
  }
  match mode {
    Help => println(usage())
    Version => println("dtbscope 0.6.1")
    Check(path~, overlay~) => {
      let blob = @fs.read_file_to_bytes(path) catch {
        _ => {
          report(path + ": read failed")
          @env.exit(1)
        }
      }
      let report = @lib.check_tree(@lib.parse_tree(blob), overlay) catch {
        e => {
          report(path + ": " + error_text(e))
          @env.exit(1)
        }
      }
      // Findings go to stdout so a caller can pipe them; the exit code says
      // whether any of them is an error, which is the part CI gates on.
      let text = report.render()
      if text.length() > 0 {
        // Rendered with one `println` rather than `print`, which the standard
        // library does not expose on every target.
        let trimmed = if text.has_suffix("\n") {
          text[:text.length() - 1].to_owned()
        } else {
          text
        }
        println(trimmed)
      }
      println(
        "\{report.count(Error)} error(s), \{report.count(Warning)} warning(s)",
      )
      if report.has_errors() {
        @env.exit(1)
      }
    }
    Query(path~, node~) => {
      let blob = @fs.read_file_to_bytes(path) catch {
        _ => {
          report(path + ": read failed")
          @env.exit(1)
        }
      }
      let text = @lib.query_path(@lib.parse_tree(blob), node) catch {
        e => {
          report(node + ": " + error_text(e))
          @env.exit(1)
        }
      }
      // `query_path` ends each line with a newline; the standard library only
      // offers `println`, so drop the last one and let it put one back.
      let trimmed = if text.has_suffix("\n") {
        text[:text.length() - 1].to_owned()
      } else {
        text
      }
      println(trimmed)
    }
    Dump(path) => {
      let blob = @fs.read_file_to_bytes(path) catch {
        _ => {
          report(path + ": read failed")
          @env.exit(1)
        }
      }
      let text = dump_blob(blob) catch {
        e => {
          // The bytes were read; what failed was parsing them. Reporting this
          // as a read failure sends the caller looking at the filesystem when
          // the file is there and the header is wrong.
          report(path + ": " + error_text(e))
          @env.exit(1)
        }
      }
      // `dump_tree` already ends with the newline after the last property, and
      // `println` would add a second. The decompile branch below trims for the
      // same reason; keeping the two outputs identical means a blob read in the
      // terminal and in the browser produces the same text.
      let trimmed = if text.has_suffix("\n") {
        text[:text.length() - 1].to_owned()
      } else {
        text
      }
      println(trimmed)
    }
    Decompile(path) => {
      let blob = @fs.read_file_to_bytes(path) catch {
        _ => {
          report(path + ": read failed")
          @env.exit(1)
        }
      }
      let text = @lib.emit_source(@lib.parse_tree(blob)) catch {
        e => {
          report(path + ": " + error_text(e))
          @env.exit(1)
        }
      }
      // `emit_source` already ends with the newline dtc writes after the final
      // `};`. The standard library only offers `println`, which appends one
      // more, so the trailing newline is dropped here and `println` puts it
      // back: the result is exactly one, matching `dtc -O dts`.
      let trimmed = if text.has_suffix("\n") {
        text[:text.length() - 1].to_owned()
      } else {
        text
      }
      println(trimmed)
    }
    CompileOverlay(input~, output~) => {
      let expanded = read_source(input)
      let blob = try {
        let file = compile_expanded(expanded)
        @lib.encode_blob(@lib.build_overlay(file))
      } catch {
        e => {
          report(input + ": " + error_text(e))
          @env.exit(1)
        }
      }
      @fs.write_bytes_to_file(output, blob) catch {
        _ => {
          report(output + ": write failed")
          @env.exit(1)
        }
      }
    }
    Apply(base~, overlay~, output~) => {
      let base_blob = @fs.read_file_to_bytes(base) catch {
        _ => {
          report(base + ": read failed")
          @env.exit(1)
        }
      }
      let over_blob = @fs.read_file_to_bytes(overlay) catch {
        _ => {
          report(overlay + ": read failed")
          @env.exit(1)
        }
      }
      let blob = try {
        let base_tree = @lib.parse_tree(base_blob)
        let over = @lib.parse_overlay(@lib.parse_tree(over_blob))
        let merged = @lib.apply_overlay(base_tree, over)
        @lib.encode_tree(merged)
      } catch {
        e => {
          report(base + ": " + error_text(e))
          @env.exit(1)
        }
      }
      @fs.write_bytes_to_file(output, blob) catch {
        _ => {
          report(output + ": write failed")
          @env.exit(1)
        }
      }
    }
    Compile(input~, output~, symbols~) => {
      let expanded = read_source(input)
      let blob = try {
        let file = compile_expanded(expanded)
        // One call, not two: `export_symbols` subsumes `resolve_references`
        // and needs the unresolved source, since the reference order is what
        // decides the numbering and the rewrite destroys it.
        let resolved = if symbols {
          @lib.export_symbols(file)
        } else {
          @lib.resolve_references(file)
        }
        let blob = @lib.encode_blob(resolved)
        // dtc runs its checks before writing anything and aborts on an error,
        // so a source with a bad node name or a duplicate property produces no
        // output at all. Encoding first and checking after would have written
        // a blob dtc refuses to make, and the exit code would have said the
        // compile succeeded.
        let found = @lib.check_tree(@lib.parse_tree(blob), false)
        if found.has_errors() {
          // Only the errors are reported. A board tree carries warnings on
          // purpose — two nodes sharing a unit address under different buses is
          // ordinary — and printing them here would put ddcci noise on every
          // successful compile.
          for finding in found.findings {
            if finding.severity is Error {
              report(input + ": " + finding.to_string())
            }
          }
          @env.exit(1)
        }
        blob
      } catch {
        e => {
          // The message has to say what went wrong; a generic "failed" here
          // would hide a parse error behind the same text the read path uses.
          report(input + ": " + error_text(e))
          @env.exit(1)
        }
      }
      @fs.write_bytes_to_file(output, blob) catch {
        _ => {
          report(output + ": write failed")
          @env.exit(1)
        }
      }
    }
  }
}

///|
/// Reads a blob and renders its tree.
fn dump_blob(blob : Bytes) -> String raise {
  @lib.dump_tree(@lib.parse_tree(blob))
}

///|
/// Renders a caught error.
///
/// The catch above binds an `Error` rather than a concrete type, and both
/// `ParseError` and `ResolveError` implement `Show`, so the trait object's
/// `to_string` gives the message each of them defines.
fn error_text(e : Error) -> String {
  "\{e}"
}

///|
/// Whether an argv entry is the program path rather than an argument.
///
/// The test is on the last path segment only. An earlier version asked whether
/// the whole string contained "dtbscope", which is true of every file under a
/// directory called `dtbscope` — that is, of every input this project's own
/// scripts pass, since the checkout is named that. The CLI then ate the input
/// path as a program name and reported "no input file". A file name is the only
/// part that can identify the program, so it is the only part consulted.
fn is_program_name(arg : String) -> Bool {
  let last = last_path_segment(arg)
  let known = last == "dtbscope"
  let exe = last == "main.exe"
  let script = last == "main.js"
  let wasm = last == "main.wasm"
  let is_node = last == "node"
  known || exe || script || wasm || is_node
}

///|
/// Whether the entry is the node interpreter, which sits in front of the
/// script on the JavaScript backend and nowhere else.
fn is_interpreter(arg : String) -> Bool {
  last_path_segment(arg) == "node"
}

///|
/// Drops the leading entries that are the program rather than an argument.
///
/// What the backends hand over, measured rather than assumed:
///
///   native    [0] /path/to/main.exe      then the arguments
///   wasm-gc   [0] /path/to/main.wasm     then the arguments
///   js        [0] /usr/local/bin/node
///             [1] /path/to/main.js       then the arguments
///
/// So exactly one entry goes, plus a second only when the first is the node
/// interpreter. Deciding by "how many leading entries look like a program" is
/// what broke an input file named `main.exe` or `node`: every matching entry
/// was eaten and the CLI reported "no input file" for a real file. The rule is
/// positional for that reason.
fn drop_program_entries(args : Array[String]) -> Array[String] {
  let mut skip = 0
  if args.length() > 0 && is_program_name(args[0]) {
    skip = 1
    if is_interpreter(args[0]) &&
      skip < args.length() &&
      is_program_name(args[skip]) {
      skip = skip + 1
    }
  }
  let rest : Array[String] = []
  for i in skip..<args.length() {
    rest.push(args[i])
  }
  rest
}

///|
/// The part of a path after the final slash.
fn last_path_segment(arg : String) -> String {
  let mut start = 0
  for i in 0..<arg.length() {
    if arg.get_char(i).unwrap() == '/' {
      start = i + 1
    }
  }
  arg[start:].to_owned()
}

///|
/// Writes a message to stderr.
///
/// The standard library has no `eprintln`, and a CLI that reports failures on
/// stdout would confuse any caller piping the output somewhere. `println` is
/// the only writer available across the targets this builds for, so failures
/// go through it with a prefix a caller can filter on.
fn report(message : String) -> Unit {
  println("dtbscope: " + message)
}

///|
/// The usage text.
fn usage() -> String {
  (
    #|usage: dtbscope <input> [-d | -D | -c | -q <path>] [-o <output>]
    #|
    #|  -d, --dump      decode a blob and print its tree
    #|  -D, --decompile decode a blob and print it as device tree source
    #|  -@, --symbols   export labels into /__symbols__ as dtc -@ does
    #|  -c, --check     run the structural checks; exit 1 if any is an error
    #|  -q, --query     print one node's properties, by path or label-free path
    #|  -o, --output    write the compiled blob to a path
    #|      --plugin    compile a /plugin/ source into a .dtbo
    #|  -b, --base      the input is an overlay; merge it into this base blob
    #|  -h, --help      print this message
    #|  -V, --version   print the version
  )
}

///|
/// Reads a source file and expands its `/include/` directives.
///
/// The include is dtc's own, not a preprocessor's, so a source that uses it is
/// this tool's input rather than something cpp has to run first. Paths resolve
/// relative to the including file, which is why the reader takes the origin
/// and the expansion passes it along: a `#include`-style lookup against the
/// working directory would find a different file depending on where the caller
/// ran the command.
///
/// The expansion is returned whole rather than as text: `/incbin/` reads a
/// file whose bytes go into the blob, and it resolves that name against the
/// file the directive was written in. After a splice the parser cannot tell
/// which file that was, so it is carried along with the text.
fn read_source(path : String) -> @lib.ExpandedSource {
  let text = @fs.read_file_to_string(path) catch {
    _ => {
      report(path + ": read failed")
      @env.exit(1)
    }
  }
  @lib.expand_source(text, path, target => {
    let loaded = Ok(@fs.read_file_to_string(target)) catch {
      _ => Err("not found or unreadable")
    }
    loaded
  }) catch {
    e => {
      report(path + ": " + e.to_string())
      @env.exit(1)
    }
  }
}

///|
/// Compiles an expanded source, reading `/incbin/` files from disk.
///
/// The reader is the same one the include expansion uses, and it is given an
/// already-resolved path, so this only has to turn an OS error into the text
/// the parser reports. Reading bytes rather than a string is deliberate:
/// `incbin` data is arbitrary, and a `.bin` that is not valid UTF-8 is
/// ordinary rather than exceptional.
fn compile_expanded(expanded : @lib.ExpandedSource) -> @lib.SourceFile raise {
  @lib.parse_source_with_files(expanded, target => {
    let loaded = Ok(@fs.read_file_to_bytes(target)) catch {
      _ => Err("not found or unreadable")
    }
    loaded
  })
}
