import brazier/build/program
import brazier/connection.{type Config, Config}
import gleam/list
import gleam/string

const idle_timeout_ms = 90_000

fn check(config: Config) -> Result(Nil, String) {
  connection.validate(config, ws_idle_timeout_ms: idle_timeout_ms)
}

pub fn the_default_settings_are_valid_test() {
  assert check(connection.default_config()) == Ok(Nil)
}

pub fn a_setting_out_of_range_is_named_test() {
  let default = connection.default_config()
  let too_small = [
    #("quiet_ms", Config(..default, quiet_ms: -1)),
    #("reconnect_first_ms", Config(..default, reconnect_first_ms: 0)),
    #("reconnect_max_ms", Config(..default, reconnect_max_ms: 0)),
    #("connect_timeout_ms", Config(..default, connect_timeout_ms: 0)),
    #("heartbeat_ms", Config(..default, heartbeat_ms: 999)),
    #("heartbeat_timeout_ms", Config(..default, heartbeat_timeout_ms: 0)),
  ]
  list.each(too_small, fn(entry) {
    let assert Error(reason) = check(entry.1)
    assert string.starts_with(reason, "connection." <> entry.0 <> " must be")
  })
  let assert Error(reason) = check(Config(..default, quiet_ms: 3_600_001))
  assert reason
    == "connection.quiet_ms must be between 0 and 3600000, got 3600001"
  assert check(Config(..default, quiet_ms: 0)) == Ok(Nil)
}

pub fn settings_that_contradict_each_other_are_refused_test() {
  let default = connection.default_config()
  let assert Error(reason) = check(Config(..default, reconnect_max_ms: 499))
  assert string.contains(reason, "reconnect_max_ms (499) must not be below")
  let assert Error(reason) =
    check(Config(..default, heartbeat_ms: idle_timeout_ms))
  assert string.contains(reason, "ws_idle_timeout_ms (90000)")
  assert check(Config(..default, heartbeat_ms: idle_timeout_ms - 1)) == Ok(Nil)
}

/// The client has the defaults built in, so a page with none set carries
/// none. Node reads the JSON this module renders with the client's parser
/// and compares.
pub fn the_client_has_the_same_defaults_test() {
  let script =
    "import { CONNECTION_DEFAULTS, parseConnectionConfig } from './brazier_client/src/brazier_client/connection.mjs';
import assert from 'node:assert/strict';
assert.deepEqual(parseConnectionConfig(process.argv[1]), CONNECTION_DEFAULTS);
console.log('SAME DEFAULTS');"
  let assert Ok(output) =
    program.run(".", "node", [
      "--input-type=module",
      "-e",
      script,
      connection.to_json(connection.default_config()),
    ])
  assert string.contains(output, "SAME DEFAULTS")
}
