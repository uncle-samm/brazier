import brazier/async.{Failed, Loading, NotAsked, Ready, Refreshing}
import brazier/internal/async_wire
import brazier/internal/wire_decode
import gleam/dynamic/decode
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/string

const states = [
  NotAsked,
  Loading,
  Refreshing(3),
  Ready(3),
  Failed("no network"),
]

pub fn load_keeps_a_value_visible_test() {
  assert list.map(states, async.load)
    == [Loading, Loading, Refreshing(3), Refreshing(3), Loading]
}

pub fn from_result_test() {
  assert async.from_result(Ok(3)) == Ready(3)
  assert async.from_result(Error("no network")) == Failed("no network")
}

pub fn map_changes_only_the_value_test() {
  assert list.map(states, async.map(_, int.to_string))
    == [NotAsked, Loading, Refreshing("3"), Ready("3"), Failed("no network")]
}

pub fn map_error_changes_only_the_error_test() {
  assert list.map(states, async.map_error(_, string.length))
    == [NotAsked, Loading, Refreshing(3), Ready(3), Failed(10)]
}

pub fn value_is_there_while_refreshing_test() {
  assert list.map(states, async.value) == [None, None, Some(3), Some(3), None]
}

pub fn is_loading_for_the_first_load_and_a_refresh_test() {
  assert list.map(states, async.is_loading) == [False, True, True, False, False]
}

pub fn view_renders_each_state_test() {
  let shown =
    list.map(
      states,
      async.view(
        _,
        not_asked: fn() { "nothing yet" },
        loading: fn() { "loading" },
        failed: fn(reason) { "failed: " <> reason },
        ready: fn(value, refreshing) {
          case refreshing {
            True -> int.to_string(value) <> ", refreshing"
            False -> int.to_string(value)
          }
        },
      ),
    )
  assert shown
    == ["nothing yet", "loading", "3, refreshing", "3", "failed: no network"]
}

// --- The wire format ---

fn decode_wire(text: String) {
  let assert Ok(data) = json.parse(text, decode.dynamic)
  async_wire.decode(data, wire_decode.int, wire_decode.string)
}

pub fn the_wire_format_is_the_one_of_a_custom_type_test() {
  let encoded =
    list.map(states, fn(state) {
      json.to_string(async_wire.encode(state, json.int, json.string))
    })
  assert encoded
    == [
      "{\"tag\":\"NotAsked\"}",
      "{\"tag\":\"Loading\"}",
      "{\"tag\":\"Refreshing\",\"arg0\":3}",
      "{\"tag\":\"Ready\",\"arg0\":3}",
      "{\"tag\":\"Failed\",\"arg0\":\"no network\"}",
    ]
  assert list.map(encoded, decode_wire) == list.map(states, Ok)
}

pub fn a_malformed_async_value_names_its_place_test() {
  assert decode_wire("{\"tag\":\"Done\",\"arg0\":3}")
    == Error(decode.DecodeError("brazier/async.Async", "Dict", []))
  assert decode_wire("{\"tag\":\"Ready\"}")
    == Error(decode.DecodeError("Field", "Nothing", ["arg0"]))
  assert decode_wire("{\"tag\":\"Ready\",\"arg0\":\"3\"}")
    == Error(decode.DecodeError("Int", "String", ["arg0"]))
  assert decode_wire("{\"tag\":\"Failed\",\"arg0\":3}")
    == Error(decode.DecodeError("String", "Int", ["arg0"]))
  assert decode_wire("{\"arg0\":3}")
    == Error(decode.DecodeError("Field", "Nothing", ["tag"]))
  assert decode_wire("[]") == Error(decode.DecodeError("Dict", "List", []))
}
