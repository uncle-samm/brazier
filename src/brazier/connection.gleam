/// How the browser keeps its connection to the server, and when the page
/// says that the connection is gone.
///
/// Every page has these behaviours without any setting. Change them with
/// `brazier.connection`:
///
/// ```gleam
/// brazier.connection(
///   app,
///   connection.Config(..connection.default_config(), quiet_ms: 1500),
/// )
/// ```
///
/// What the page shows, and the CSS to show it with, is in
/// docs/LOADING.md.
import gleam/int
import gleam/json
import gleam/list

/// The connection settings of every page of an app, in milliseconds.
pub type Config {
  Config(
    /// How long a connection may be away before the page shows
    /// `reconnecting` or `offline`. A shorter loss is never seen. 0 shows
    /// every loss at once.
    quiet_ms: Int,
    /// The wait before the first try to reconnect after the network or the
    /// server went away. Each further try waits twice as long. Between half
    /// and all of the wait is used, at random, so the pages of a restarted
    /// server do not all return at once.
    reconnect_first_ms: Int,
    /// The longest wait between two such tries.
    reconnect_max_ms: Int,
    /// How long a new WebSocket may take to open before the browser gives
    /// it up and tries another.
    connect_timeout_ms: Int,
    /// How often the browser asks the server for a sign of life. It must be
    /// shorter than the server's `ws_idle_timeout_ms`
    /// (`transport.SecurityLimits`), which closes a silent connection.
    heartbeat_ms: Int,
    /// How long the answer may take before the browser takes the connection
    /// for dead and opens another.
    heartbeat_timeout_ms: Int,
  )
}

/// The settings of an app that sets none.
pub fn default_config() -> Config {
  Config(
    quiet_ms: 700,
    reconnect_first_ms: 500,
    reconnect_max_ms: 5000,
    connect_timeout_ms: 10_000,
    heartbeat_ms: 15_000,
    heartbeat_timeout_ms: 8000,
  )
}

/// The longest a setting may be: an hour. Browser timers hold at most
/// 2^31 - 1 ms and fire at once above it.
pub const max_setting_ms = 3_600_000

/// Check the settings against each other and against the server's idle
/// timeout. The error names the setting and what it must be.
@internal
pub fn validate(
  config: Config,
  ws_idle_timeout_ms ws_idle_timeout_ms: Int,
) -> Result(Nil, String) {
  let out_of_range =
    list.find(settings(config), fn(setting) {
      let #(name, value) = setting
      value < least(name) || value > max_setting_ms
    })
  case out_of_range {
    Ok(#(name, value)) ->
      Error(
        "connection."
        <> name
        <> " must be between "
        <> int.to_string(least(name))
        <> " and "
        <> int.to_string(max_setting_ms)
        <> ", got "
        <> int.to_string(value),
      )
    Error(Nil) ->
      case
        config.reconnect_max_ms < config.reconnect_first_ms,
        config.heartbeat_ms >= ws_idle_timeout_ms
      {
        True, _ ->
          Error(
            "connection.reconnect_max_ms ("
            <> int.to_string(config.reconnect_max_ms)
            <> ") must not be below reconnect_first_ms ("
            <> int.to_string(config.reconnect_first_ms)
            <> ")",
          )
        False, True ->
          Error(
            "connection.heartbeat_ms ("
            <> int.to_string(config.heartbeat_ms)
            <> ") must be below the security limit ws_idle_timeout_ms ("
            <> int.to_string(ws_idle_timeout_ms)
            <> "), or the server closes every quiet connection",
          )
        False, False -> Ok(Nil)
      }
  }
}

fn least(name: String) -> Int {
  case name {
    "quiet_ms" -> 0
    // The client sends no two heartbeats within 500 ms.
    "heartbeat_ms" -> 1000
    _ -> 1
  }
}

/// The settings as the JSON object the browser reads
/// (`parseConnectionConfig` in brazier_client/src/brazier_client/connection.mjs).
@internal
pub fn to_json(config: Config) -> String {
  settings(config)
  |> list.map(fn(setting) { #(setting.0, json.int(setting.1)) })
  |> json.object
  |> json.to_string
}

fn settings(config: Config) -> List(#(String, Int)) {
  [
    #("quiet_ms", config.quiet_ms),
    #("reconnect_first_ms", config.reconnect_first_ms),
    #("reconnect_max_ms", config.reconnect_max_ms),
    #("connect_timeout_ms", config.connect_timeout_ms),
    #("heartbeat_ms", config.heartbeat_ms),
    #("heartbeat_timeout_ms", config.heartbeat_timeout_ms),
  ]
}
