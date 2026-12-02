//// A process's log context (`brazier/log.context`): the fields every line
//// it logs carries in the logger's metadata, and the ones a session's
//// runtime sets itself. A session's id is a bearer secret, so only its
//// label (`session.log_label`) is ever in a context.

import brazier/await
import brazier/effect
import brazier/error
import brazier/internal/context
import brazier/internal/log_path
import brazier/log
import brazier/runtime
import brazier/session
import gleam/erlang/process
import gleam/list
import gleam/option
import gleam/string
import gleam/uri

const session_id = "a-session-id-that-is-a-bearer-secret-0123456789"

pub fn context_merges_and_forgets_test() {
  log.forget(["a", "b", "c"])
  log.context([#("a", "1"), #("b", "2")])
  log.context([#("b", "3"), #("c", "4")])
  assert log.current_context() == [#("a", "1"), #("b", "3"), #("c", "4")]
  log.forget(["a", "c"])
  assert log.current_context() == [#("b", "3")]
  log.forget(["b"])
  assert log.current_context() == []
}

pub fn a_line_carries_its_process_context_test() {
  let #(Nil, lines) =
    capture(fn() {
      log.context([#("user", "sam")])
      log.warning("brazier.test", "with a context")
      log.forget(["user"])
      log.warning("brazier.test", "without one")
    })
  assert lines
    == [
      #("[brazier.test] with a context", [#("user", "sam")]),
      #("[brazier.test] without one", []),
    ]
}

/// A Gleam line names its module in the metadata, as an Erlang one does,
/// so a structured handler need not parse it out of the text.
pub fn a_line_names_its_module_test() {
  let #(Nil, lines) =
    capture_modules(fn() { log.warning("brazier.test", "named") })
  assert lines == [#("[brazier.test] named", "brazier.test")]
}

/// Brazier's lines, Gleam's and Erlang's, pass the filters of OTP's
/// default handler, which drops a line in any domain but OTP's: a
/// `[brazier]` domain once hid every one of them from the terminal.
pub fn the_default_handler_logs_brazier_lines_test() {
  assert default_handler_passes(fn() {
    log.warning("brazier.test", "from Gleam")
    erlang_warning("brazier.test", "from Erlang")
  })
}

pub fn the_session_label_is_not_the_session_test() {
  let label = session.log_label(session_id)
  assert string.length(label) == 16
  assert string.starts_with(session.binding_fingerprint(session_id), label)
  assert !string.contains(session_id, label)
  assert session.log_label("another session") != label
}

pub fn a_path_field_has_no_query_and_no_quotes_test() {
  assert log_path.field("/users/7?token=abc#top") == "/users/7"
  assert log_path.field("/docs#intro") == "/docs"
  let long = "/" <> string.repeat("é", 200)
  let cut = log_path.field(long)
  assert string.byte_size(cut) <= log_path.max_bytes
  assert string.starts_with(long, cut)
}

/// The runtime's lines say which session and page; its navigations move
/// the page. The session's id is in none of them.
pub fn a_runtime_carries_its_session_and_path_test() {
  let #(#(rt, conn), started) =
    capture(fn() {
      let assert Ok(rt) = runtime.start(config(), page("/users/7?token=abc"))
        as "the runtime must start"
      let conn = process.new_subject()
      process.send(rt, runtime.ClientConnected(conn_id: "c", subject: conn))
      process.send(rt, runtime.ClientJoined(conn_id: "c", token: "", path: "/"))
      let assert Ok(_) = process.receive(conn, await.deadline_ms)
        as "the join is answered"
      #(rt, conn)
    })
  let label = session.log_label(session_id)
  let assert Ok(#(_, ctx)) =
    list.find(started, fn(line) {
      string.contains(line.0, "Runtime initialising")
    })
    as "the runtime says it is starting, from its own process"
  assert ctx == [#("path", "/users/7"), #("session", label)]
  let #(Nil, navigated) =
    capture(fn() {
      process.send(
        rt,
        runtime.ClientNavigated(conn_id: "c", path: "/docs?x=1", clock: 1),
      )
      let assert Ok(_) = process.receive(conn, await.deadline_ms)
        as "the navigation is answered"
      Nil
    })
  let assert Ok(#(_, ctx)) =
    list.find(navigated, fn(line) { string.contains(line.0, "Navigation") })
    as "the runtime logs the navigation"
  assert ctx == [#("session", label), #("path", "/docs")]
  list.each(list.append(started, navigated), fn(line) {
    let #(text, ctx) = line
    assert !string.contains(text, session_id)
    assert !list.any(ctx, fn(field) { string.contains(field.1, session_id) })
  })
}

/// What the app adds to the context in `init`, in the connection's
/// handler, the runtime's own lines carry too; the connection does not,
/// and the runtime's own fields win.
pub fn a_runtime_inherits_what_init_adds_test() {
  let config =
    runtime.RuntimeConfig(..config(), init: fn(_ctx) {
      log.context([#("user", "sam"), #("path", "/forged")])
      Ok(#(0, effect.none()))
    })
  let #(_, lines) =
    capture(fn() {
      let assert Ok(_) =
        runtime.start_and_connect(
          config,
          page("/users/7"),
          "c1",
          process.new_subject(),
        )
        as "the runtime must start"
      Nil
    })
  let label = session.log_label(session_id)
  let assert Ok(#(_, ctx)) =
    list.find(lines, fn(line) {
      string.contains(line.0, "Runtime initialising")
    })
    as "the runtime says it is starting, from its own process"
  assert ctx == [#("user", "sam"), #("path", "/users/7"), #("session", label)]
  // The connection's handler keeps what it had, with what init added.
  assert list.key_find(log.current_context(), "conn") == Ok("c1")
  assert list.key_find(log.current_context(), "user") == Ok("sam")
  log.forget(["conn", "user", "path", "session"])
}

/// A runtime started outside the transport leaves its caller's context as
/// it was.
pub fn the_caller_keeps_its_context_test() {
  log.forget(["session", "path", "conn"])
  let assert Ok(_) = runtime.start(config(), page("/"))
  assert log.current_context() == []
}

fn page(path: String) -> context.Context {
  let assert Ok(parsed) = uri.parse(path)
  context.new(
    uri: uri.Uri(
      ..uri.empty,
      scheme: option.Some("http"),
      host: option.Some("localhost"),
      path: parsed.path,
      query: parsed.query,
    ),
    cookies: [],
    is_connected: True,
    session_id: Ok(session_id),
  )
}

fn config() -> runtime.RuntimeConfig(Int, Nil) {
  runtime.RuntimeConfig(
    init: fn(_ctx) { Ok(#(0, effect.none())) },
    update: fn(model, _msg) { #(model, effect.none()) },
    encode_model: fn(_model) { "{}" },
    decode_event: fn(_name, _handler_id, _data, _path) {
      Error(error.RuntimeError(reason: "this test sends no events"))
    },
    restore_model: option.None,
    route: option.None,
    dynamic_subscriptions: option.None,
    on_notify: option.None,
    on_notification: option.None,
    secret_key: "",
    presence: option.None,
    title: option.None,
    streams: runtime.no_streams(),
  )
}

@external(erlang, "brazier_log_context_test_ffi", "default_handler_passes")
fn default_handler_passes(run: fn() -> Nil) -> Bool

@external(erlang, "brazier_log_ffi", "warning")
fn erlang_warning(context: String, text: String) -> Nil

@external(erlang, "brazier_log_context_test_ffi", "capture_modules")
fn capture_modules(run: fn() -> a) -> #(a, List(#(String, String)))

@external(erlang, "brazier_log_context_test_ffi", "capture")
fn capture(run: fn() -> a) -> #(a, List(#(String, List(#(String, String)))))
