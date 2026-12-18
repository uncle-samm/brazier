# Error Handling

All framework errors use `BrazierError` from `src/brazier/error.gleam`.

## Error Variants

| Variant | When it occurs |
|---------|----------------|
| `TransportError` | WebSocket bind/send failure |
| `CodecError` | Malformed JSON from client (carries raw payload) |
| `RuntimeError` | Event decode failure, unknown handler |
| `DiffError` | VDOM diffing failure |
| `RenderError` | SSR rendering failure |
| `RouteError` | Route matching or codegen failure |
| `EffectError` | Effect execution failure |
| `SessionError` | Token expired, state recovery failure |
| `ConfigError` | Missing init/update, invalid config |
| `InitRejected` | The app's `init` returned `Error(InitError)` on the connected mount |

## Errors in `init`

`init` returns `Result(_, InitError)`. Build the error with
`error.unavailable(reason)` (503) or `error.refuse(status, reason)` (any status
from 400 to 599; another status crashes, because it is a bug in the app).

| Where | `Error(InitError)` | `init` crashes |
|---|---|---|
| HTML render | A static error page with the error's status; the bundle is not loaded and no join cookie is set | 500, with no join cookie |
| WebSocket mount | Close with `4000 + status` (4503, 4404, ...) and the reason `init refused` | Close with 1011 and the reason `startup failure` |

The reason is logged, as an error for a 5xx status and as a warning for a 4xx
one, and never sent to the browser. The browser reloads the page on 4400 to
4499, at most 3 times per tab within 60 seconds (after that it shows an error
state instead), and reconnects with backoff on any other close, 4500 to 4599
and 1011 included. [LOADING.md](LOADING.md#connection-states) has the states the
page shows meanwhile. See
[WIRE_PROTOCOL.md](WIRE_PROTOCOL.md#client-connection-behaviour). A static error page (a refusal,
an init crash, an unknown route, a missing bundle) opens no session, so it
neither sets the `brazier_join_token` cookie nor replaces one that another tab
is still joining with. `auth.init_from_session` answers a
session store outage with `error.unavailable`. See
[GETTING_STARTED.md](GETTING_STARTED.md#refusing-in-init).

A connection whose runtime does not start is logged once, where the cause is
known, with the connection id and page: a crash in `init` or the initial
route with its class, reason and stacktrace; a refusal at its status's level;
a presence refusal with its tracker. The layers between log the same failure
at debug, and the transport logs the close it answers with at info.

## Runtime Crashes

A runtime that crashes after it started (in `update`, the view or the codec)
dies with the crash's reason, and its connections close and reconnect to a
new one. Before it dies it emits `[brazier, runtime, stop]` with reason `crash`
and the reason as `error`; a runtime stopped by an exit signal (a linked
process failing) emits it with reason `exit`. See
[TELEMETRY.md](TELEMETRY.md).

## Transport Errors

A text message that does not decode gets an `error` frame with the reason
`Invalid message`; the raw text is never logged or echoed, only its size.
After `ws_max_decode_errors` (default 10) such messages the connection
closes with 1008. A message over `max_message_bytes` (default 64 KB)
closes the connection with 1009 ("message too big"), checked from the frame
header before the payload is buffered. See [SECURITY.md](SECURITY.md).

A connection whose client cannot keep up (more than `ws_max_outbound_queue`
messages waiting, default 1000) closes with 1013 and emits one
`[brazier, ws, backpressure]` event. That close, and a connection handler
that crashes or is killed, ends only that connection: the others on the
listener keep sending and receiving (`backpressure_isolation_test`). See
[Backpressure](WIRE_PROTOCOL.md#backpressure).

The runtime checks the same bound before each send to a connection. A
handler more than 1000 messages behind is logged once at warning, sent one
`CloseForBackpressure` and forgotten: later updates send it nothing, and
its stream windows are dropped. A handler that has exited is not slow: the
send finds it gone, logs it at info and forgets it. The runtime also
monitors each connection's handler, as `Phoenix.Channel.Server` monitors
its transport, so a handler that crashes or is killed without a disconnect
is forgotten when its DOWN arrives (logged at info). A disconnect for a
connection already forgotten is logged at debug
(`runtime_backpressure_test`). Each forgotten connection also emits
`[brazier, runtime, connection, forgotten]` with `reason` `slow` or
`down` (see [TELEMETRY.md](TELEMETRY.md)).

## Rate Limiting

Each connection may send `max_events_per_second` events per one-second
window (default 50); each event in a batch counts. An event over the budget
is dropped and answered with `{"type":"error","reason":"Rate limited"}`.
Heartbeats have their own limit of 2 per second: one over it is not acked.
Every rejection counts as a violation, and a connection with more than
`ws_max_rate_violations` (default 100) closes with 1008. A new window
resets the budget and forgives earlier violations. The limit is not
advertised to the client, as in Phoenix channels; the generated client
paces itself at 40 messages per second, and a `max_events_per_second`
below 50 is logged as a warning when the listener starts.

## Stale Builds

A `join` carries the build id of the client bundle its page loaded. When the
server serves another bundle (the app was redeployed or rebuilt since the
page loaded), it closes with 4499 `stale build`, and the client reloads
behind its reload guard to get the current bundle. The server reads its
client manifest when it starts, and one that cannot read it does not start;
a join that finds no loaded bundle closes with 1011 and logs an error.
`error.refuse(499, _)` is a programming error and crashes `init`, so no
`init` refusal shares the stale-build close code.

## Join Tokens

A join token lives 24 hours. A token that does not verify (malformed, badly
signed, expired, or issued to another browser session), a token model that
`restore` refuses, and, while state recovery is enabled, a missing token or
a token without a model each refuse the connection before `init` runs: the
socket closes with 4400 and the browser reloads the page for a fresh token.
The refusal is logged with its reason.

A page whose join token would not fit in a cookie (over
`ssr.join_token_cookie_budget_bytes`, 3800 bytes; the state-recovery model
is too large) is refused with a plain-text 500 and no cookie. The error log
names the page and the token size, and `[brazier, ssr, join_token,
too_large]` is emitted. Keep less client-visible state, or do not use state
recovery.

## Model Size Limits

The client-visible model JSON is measured before it is sent. Over 1 MB logs
a warning. Over 5 MB logs an error, sends nothing but an `error` frame
(`Model too large: ...`) to the affected connections, and drops the cached
model, so they resync with a full model once it shrinks.

## Crashes in `update` and the View

There is no rescue around `update` or the view: a crash in either is a
runtime crash (see [Runtime Crashes](#runtime-crashes)). Return an error
value from `update` instead of crashing when the failure is expected.

## Handling Errors in Update

Match on `Result` in `update`. For effects that can fail, send an error
message back:

<!-- docs-check: wrap
import brazier/effect.{type Effect}
import gleam/option.{type Option, Some}

pub type Model {
  Model(name: String, saved: Bool, error: Option(String))
}

pub type Msg {
  Save
}

fn validate(model: Model) -> Result(Model, String) {
  case model.name {
    "" -> Error("a name is required")
    _ -> Ok(model)
  }
}

pub fn run(model: Model) -> #(Model, Effect(Msg)) {
  update(model, Save)
}

{{block}}
-->
```gleam
fn update(model: Model, msg: Msg) -> #(Model, Effect(Msg)) {
  case msg {
    Save ->
      case validate(model) {
        Ok(_) -> #(Model(..model, saved: True), effect.none())
        Error(reason) -> #(Model(..model, error: Some(reason)), effect.none())
      }
  }
}
```
