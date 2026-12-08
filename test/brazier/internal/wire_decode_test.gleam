//// `brazier/internal/wire_decode` reads the wire format the same way on
//// Erlang (the server codec) and JavaScript (the client entry), with the
//// errors `gleam/dynamic/decode` reports for the same value.
////
//// The cases are in `wire_decode_cases`. The JavaScript run writes a small
//// JavaScript-target project in `build/brazier_wire_decode_js_check` with
//// copies of `wire_decode.gleam`, its `.mjs` FFI and the cases module, as
//// the client build copies them, and runs it under node.

import brazier/build/files
import brazier/build/program
import brazier/internal/wire_decode
import brazier/internal/wire_decode_cases.{Erlang}
import gleam/dynamic.{type Dynamic}
import gleam/list
import gleam/string

const project = "build/brazier_wire_decode_js_check"

/// An eunit test with a timeout in seconds: `{timeout, Seconds, Fun}`. The
/// first run compiles the standard library for JavaScript.
pub type Timeout {
  Timeout(seconds: Int, test_: fn() -> Nil)
}

pub fn erlang_cases_test() {
  let failures = wire_decode_cases.check_all(Erlang)
  let assert [] = failures
    as {
      "wire_decode_test: Erlang cases failed:\n  "
      <> string.join(failures, "\n  ")
    }
  // The cases cover failures as well as values that decode.
  let assert True =
    list.any(wire_decode_cases.cases(), fn(case_) {
      string.starts_with(case_.expected, "error:")
    })
  let assert True =
    list.any(wire_decode_cases.cases(), fn(case_) {
      string.starts_with(case_.expected, "ok:")
    })
}

pub fn javascript_cases_test_() -> Timeout {
  Timeout(180, fn() {
    write_project()
    let assert Ok(output) =
      program.run(project, "gleam", ["run", "-m", "wire_decode_js_check"])
      as "wire_decode_test: the JavaScript check project runs"
    let assert True = string.contains(output, "WIRE JS DONE")
      as "wire_decode_test: the check program finished"
    let failures =
      output
      |> string.split("\n")
      |> list.filter_map(fn(line) {
        case line {
          "F:" <> failure -> Ok(failure)
          _ -> Error(Nil)
        }
      })
    let assert [] = failures
      as {
        "wire_decode_test: JavaScript cases failed:\n  "
        <> string.join(failures, "\n  ")
      }
    Nil
  })
}

/// On JavaScript, `memo`, `list` and `entries` cache decoded Gleam values per
/// JSON object/array reference in WeakMaps so unchanged subtrees after
/// `patch.mjs`'s copy-on-write `applyOps` reuse the exact cached value without
/// re-running inner decoders.
pub fn javascript_memo_reuses_unchanged_subtrees_test_() -> Timeout {
  Timeout(180, fn() {
    write_project()
    let assert Ok(_) = program.run(project, "gleam", ["build"])
      as "wire_decode_test: JS project builds"
    let assert Ok(_) =
      files.write_if_changed(project <> "/memo_check.mjs", memo_check_script)
      as "wire_decode_test: memo_check.mjs is writable"
    let assert Ok(output) = program.run(project, "node", ["memo_check.mjs"])
      as "wire_decode_test: memo_check.mjs runs cleanly"
    let assert True = string.contains(output, "MEMO JS OK")
      as { "wire_decode_test: memo check output: " <> output }
    Nil
  })
}

/// A tuple element index outside the tuple is a bug in the generated
/// decoder, not bad input: it crashes instead of reporting a decode error.
pub fn element_index_outside_the_tuple_crashes_test() {
  let data = dynamic.list([dynamic.int(1), dynamic.int(2)])
  let assert Ok(Ok(2)) =
    rescue(fn() { wire_decode.element(data, 1, 2, wire_decode.int) })
  let assert Error(#("error", _)) =
    rescue(fn() { wire_decode.element(data, 2, 2, wire_decode.int) })
  let assert Error(#("error", _)) =
    rescue(fn() { wire_decode.element(data, -1, 2, wire_decode.int) })
  Nil
}

/// `failure` reports what was found the way `dynamic.classify` names it.
pub fn failure_classifies_the_value_test() {
  let decode_error = wire_decode.failure("Int", dynamic.string("seven"))
  let assert "Int" = decode_error.expected
  let assert "String" = decode_error.found
  let assert [] = decode_error.path
  Nil
}

@external(erlang, "brazier_telemetry_test_ffi", "rescue")
fn rescue(run: fn() -> a) -> Result(a, #(String, Dynamic))

fn write_project() -> Nil {
  let copy = fn(from) {
    let assert Ok(text) = files.read(from)
      as "wire_decode_test: the framework sources are readable"
    text
  }
  let sources = [
    #("gleam.toml", gleam_toml),
    #(
      "src/brazier/internal/wire_decode.gleam",
      copy("src/brazier/internal/wire_decode.gleam"),
    ),
    #(
      "src/brazier_wire_decode_ffi.mjs",
      copy("src/brazier_wire_decode_ffi.mjs"),
    ),
    #(
      "src/brazier/internal/wire_decode_cases.gleam",
      copy("test/brazier/internal/wire_decode_cases.gleam"),
    ),
    #("src/wire_decode_js_check.gleam", check_source),
  ]
  list.each(sources, fn(file) {
    let assert Ok(_written) =
      files.write_if_changed(project <> "/" <> file.0, file.1)
      as "wire_decode_test: the check project is writable"
  })
}

const gleam_toml =
  "name = \"wire_decode_js_check\"
version = \"0.1.0\"
target = \"javascript\"

[dependencies]
gleam_stdlib = { path = \"../packages/gleam_stdlib\" }
gleam_json = { path = \"../packages/gleam_json\" }
"

const check_source =
  "import brazier/internal/wire_decode_cases.{Javascript}
import gleam/io
import gleam/list

pub fn main() -> Nil {
  list.each(wire_decode_cases.check_all(Javascript), fn(failure) {
    io.println(\"F:\" <> failure)
  })
  io.println(\"WIRE JS DONE\")
}
"

const memo_check_script =
  "import assert from 'node:assert/strict';
import * as wire from './build/dev/javascript/wire_decode_js_check/brazier_wire_decode_ffi.mjs';
import * as dictMod from './build/dev/javascript/gleam_stdlib/gleam/dict.mjs';
import { Result$Ok, Result$isOk, Result$Ok$0 } from './build/dev/javascript/wire_decode_js_check/gleam.mjs';
import { applyOps } from '../../brazier_client/src/brazier_client/patch.mjs';

let itemDecodes = 0;
function decodeItem(raw) {
  return wire.memo('decode_type__item', raw, () => {
    itemDecodes++;
    const id = wire.field(raw, 'id', wire.string);
    if (!Result$isOk(id)) return id;
    return Result$Ok({ id: Result$Ok$0(id) });
  });
}

const model0 = {
  counter: 0,
  items: [{ id: 'a' }, { id: 'b' }, { id: 'c' }],
  meta: { x: 1, y: 2 },
};

const list0 = wire.list(model0.items, decodeItem);
assert.equal(Result$isOk(list0), true);
assert.equal(itemDecodes, 3, 'first decode decodes all 3 items');

const dict0 = wire.entries(model0.meta, Result$Ok, wire.int, dictMod.new$(), dictMod.insert);
assert.equal(Result$isOk(dict0), true);

// Patch only /counter: items and meta keep exact JS references via copy-on-write.
const model1 = applyOps(model0, [{ op: 'replace', path: '/counter', value: 1 }]);
assert.strictEqual(model1.items, model0.items);
assert.strictEqual(model1.meta, model0.meta);

const list1 = wire.list(model1.items, decodeItem);
assert.strictEqual(list1, list0, 'unchanged list reuses exact cached decoded value');
assert.equal(itemDecodes, 3, 'unchanged list runs 0 element decodes');

const dict1 = wire.entries(model1.meta, Result$Ok, wire.int, dictMod.new$(), dictMod.insert);
assert.strictEqual(dict1, dict0, 'unchanged dict reuses exact cached decoded value');

// Patch one item in the list: array is shallow-copied, unchanged items reuse cached values.
const model2 = applyOps(model1, [{ op: 'replace', path: '/items/1/id', value: 'b2' }]);
assert.notStrictEqual(model2.items, model1.items);
assert.strictEqual(model2.items[0], model1.items[0]);
assert.strictEqual(model2.items[2], model1.items[2]);

const list2 = wire.list(model2.items, decodeItem);
assert.equal(Result$isOk(list2), true);
assert.equal(itemDecodes, 4, 'only the 1 modified item is re-decoded; 2 unchanged items hit WeakMap');

// Different memo tags on the same JS object never collide.
const alt = wire.memo('decode_type__other', model0.items[0], () => Result$Ok({ other: true }));
assert.deepEqual(Result$Ok$0(alt), { other: true });

// Failed decodes are never cached.
let failCalls = 0;
const badObj = { id: 123 };
const failRun = () => { failCalls++; return wire.field(badObj, 'id', wire.string); };
assert.equal(Result$isOk(wire.memo('decode_type__bad', badObj, failRun)), false);
assert.equal(Result$isOk(wire.memo('decode_type__bad', badObj, failRun)), false);
assert.equal(failCalls, 2, 'errors are not cached');

console.log('MEMO JS OK');
"
