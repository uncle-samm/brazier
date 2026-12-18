/// The wire format of `brazier/async.Async` in the generated codecs: the one
/// a custom type with these variants has (`brazier/build/codec_gen`),
/// `{"tag": "Ready", "arg0": value}`. The codecs cannot generate it, since
/// they refuse generic types, so it is written here once for every `value`
/// and `error`.
import brazier/async.{type Async, Failed, Loading, NotAsked, Ready, Refreshing}
import brazier/internal/wire_decode.{type Decoder}
import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode.{type DecodeError}
import gleam/json.{type Json}
import gleam/result

pub fn encode(
  async: Async(value, error),
  of_value: fn(value) -> Json,
  of_error: fn(error) -> Json,
) -> Json {
  case async {
    NotAsked -> tagged("NotAsked", [])
    Loading -> tagged("Loading", [])
    Refreshing(value:) -> tagged("Refreshing", [#("arg0", of_value(value))])
    Ready(value:) -> tagged("Ready", [#("arg0", of_value(value))])
    Failed(error:) -> tagged("Failed", [#("arg0", of_error(error))])
  }
}

fn tagged(tag: String, fields: List(#(String, Json))) -> Json {
  json.object([#("tag", json.string(tag)), ..fields])
}

pub fn decode(
  data: Dynamic,
  value_decoder: Decoder(value),
  error_decoder: Decoder(error),
) -> Result(Async(value, error), DecodeError) {
  use tag <- result.try(wire_decode.field(data, "tag", wire_decode.string))
  case tag {
    "NotAsked" -> Ok(NotAsked)
    "Loading" -> Ok(Loading)
    "Refreshing" ->
      wire_decode.field(data, "arg0", value_decoder) |> result.map(Refreshing)
    "Ready" ->
      wire_decode.field(data, "arg0", value_decoder) |> result.map(Ready)
    "Failed" ->
      wire_decode.field(data, "arg0", error_decoder) |> result.map(Failed)
    _ -> Error(wire_decode.failure("brazier/async.Async", data))
  }
}
