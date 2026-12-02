/// Brazier's structured logging module.
/// Wraps the `logging` package with consistent formatting and context.
/// All log messages include the module/function context for traceability.
///
/// A process can carry a log context (`context`): fields every line it
/// logs carries in the logger's metadata, under `brazier_ctx`, as a list
/// of `#(key, value)` strings. A session's runtime carries `session`
/// (`session.log_label`) and `path`, a connection's handler `conn` too,
/// and an app adds its own (the signed-in user, say) from its `init` or
/// `update`. The browser's `brazier/log` has none. The text the
/// `logging` package prints does not show them; a handler that writes
/// structured lines (JSON for a log store) reads them, and the module
/// context, from the metadata (`brazier_context`), which every line
/// carries, from Gleam and from Brazier's Erlang modules alike.
///
/// Each level function asks the logger whether the level is enabled
/// (`logger:allow/2`, the check OTP's `?LOG_DEBUG` macros make) before it
/// builds the line, so a disabled debug call costs one ETS lookup instead
/// of a string concatenation and a logger call. What is logged is the same.
import gleam/list
import logging

/// Initialize the logging system. Must be called once at application startup.
pub fn configure() -> Nil {
  logging.configure()
}

/// Set the minimum log level. Messages below this level are filtered out.
pub fn set_level(level: logging.LogLevel) -> Nil {
  logging.set_level(level)
}

/// Log an info-level message with module context.
/// Use for: state transitions, successful operations, lifecycle events.
pub fn info(module: String, message: String) -> Nil {
  emit(logging.Info, module, message)
}

/// Log a debug-level message with module context.
/// Use for: detailed tracing, variable values, internal state.
pub fn debug(module: String, message: String) -> Nil {
  emit(logging.Debug, module, message)
}

/// Log a warning-level message with module context.
/// Use for: unexpected but handled conditions, deprecations.
pub fn warning(module: String, message: String) -> Nil {
  emit(logging.Warning, module, message)
}

/// Log an error-level message with module context.
/// Use for: failures, unrecoverable errors, assertion violations.
pub fn error(module: String, message: String) -> Nil {
  emit(logging.Error, module, message)
}

fn emit(level: logging.LogLevel, module: String, message: String) -> Nil {
  case allowed(level) {
    True -> log_line(level, module, "[" <> module <> "] " <> message)
    False -> Nil
  }
}

/// Logs the finished `line` with `module` in the metadata
/// (`brazier_context`), as Brazier's Erlang modules do, so a handler that
/// writes structured lines can name the module without parsing the text.
@external(erlang, "brazier_log_ffi", "line")
fn log_line(level: logging.LogLevel, module: String, line: String) -> Nil

/// Whether the logger would pass an event at `level` (`logger:allow/2`).
@external(erlang, "brazier_log_ffi", "allowed")
fn allowed(level: logging.LogLevel) -> Bool

// === Context ===

/// Adds `fields` to this process's log context: every line it logs from
/// now on carries them in the logger's metadata (`brazier_ctx`). A key
/// already there takes the new value.
pub fn context(fields: List(#(String, String))) -> Nil {
  let keys = list.map(fields, fn(field) { field.0 })
  current_context()
  |> list.filter(fn(field) { !list.contains(keys, field.0) })
  |> list.append(fields)
  |> set_context
}

/// Takes `keys` out of this process's log context.
pub fn forget(keys: List(String)) -> Nil {
  current_context()
  |> list.filter(fn(field) { !list.contains(keys, field.0) })
  |> set_context
}

/// This process's log context, to hand to a process it starts.
@external(erlang, "brazier_log_ffi", "get_context")
pub fn current_context() -> List(#(String, String))

@external(erlang, "brazier_log_ffi", "set_context")
fn set_context(fields: List(#(String, String))) -> Nil
