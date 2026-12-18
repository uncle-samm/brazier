# Loading, Waiting and Reconnecting

A page waits in four ways: for the server to answer an event, for work the
server takes a while to do, for another page of the app, and for a lost
connection to come back. Brazier knows about each of them, so an app does not
have to keep track: it styles what the client puts on the page, and marks the
few elements that need more.

`examples/loading` shows all of it in one small app.

## What you get without doing anything

| On | Attribute | While |
|----|-----------|-------|
| `<html>` | `data-brazier-connection="STATE"` | always, see [Connection states](#connection-states) |
| `<html>` | `data-brazier-pending="N"` | N events or navigations are waiting for the server's answer |
| `<html>` | `data-brazier-navigating=""` | a navigation is waiting for its page |
| the element | `data-brazier-loading="EVENT"` and `aria-busy="true"` | its click, double click, submit or change is waiting for the server's answer |

The client sets these and takes them away. A view cannot set them: the name
policy refuses them ([HTML_ELEMENTS.md](HTML_ELEMENTS.md#attributes-brazierattribute)).

An element's mark ends when the server has handled that very event, not when
some other update arrives. The client numbers its events and each update says
up to which number the server has come. When the connection is lost for good,
every mark is taken away, so none stays behind.

Typing, focus, scrolling and pointer moves do not mark their element: they
come many at a time, and a field that says it is busy on every key would
flicker. They do count in `data-brazier-pending`.

## Connection states

| State | Meaning |
|-------|---------|
| `connecting` | The page is loaded and its first connection is being made |
| `connected` | The page shows the server's model |
| `reconnecting` | The connection has been away for longer than the quiet period, and the client keeps trying |
| `offline` | The same, and the browser says it has no network |
| `error` | The client has stopped trying. Only loading the page again helps |

A short loss is never shown. The state stays what it was for the first 700 ms
(`quiet_ms`), so a page does not flash on a phone that changes networks or a
server that restarts quickly.

A bar that needs no code in the app:

```css
.connection { display: none; }
html[data-brazier-connection=reconnecting] .connection.reconnecting,
html[data-brazier-connection=offline] .connection.offline,
html[data-brazier-connection=error] .connection.error { display: block; }

/* Dim the page only when a navigation takes long enough to notice. */
html[data-brazier-navigating] main { opacity: .6; transition: opacity .15s .15s; }
[data-brazier-loading] { cursor: progress; }
[aria-disabled=true] { opacity: .5; }
```

The client code of a hook can listen instead:

```js
window.addEventListener("brazier:connection", (event) => {
  console.log(event.detail.state, "was", event.detail.previous);
});

window.brazierClient.connection(); // { state, pending, navigating }
window.brazierClient.reconnect();  // try now, for a "Try again" button
```

## What happens to a click while disconnected

By default the event waits and is sent, in order, once the connection is
back. That is right for typing, a toggle or "Add to cart".

It is wrong for an action that must not happen later than the user meant it.
Mark that element, or anything around it, with `attribute.online_only()`:

```gleam
import brazier/attribute
import brazier/element.{type Element}
import brazier/event
import brazier/html

pub type Msg {
  Deleted
}

pub fn delete_button() -> Element(Msg) {
  html.button([attribute.online_only(), event.on_click(Deleted)], [
    html.text("Delete"),
  ])
}
```

While the page shows `reconnecting`, `offline` or `error`:

- the client does not send the element's events, and they go no further in the
  page, as with a disabled button;
- the element has `aria-disabled="true"`;
- each refused event dispatches `brazier:refused` on the element. It bubbles,
  and its `detail` is `{ event, connection }`, for a page that wants to say
  why nothing happened.

A link to another page of the app inside an `online_only` element is refused
in the same way, with `navigate` as the `event`. One clicked within the quiet
period does navigate, when the connection is back: the address has changed
already, and a page that comes late does no harm.

Any other event made within the quiet period, or still held back by a
debounce, waits for the connection. If that period ends first, the event is
dropped and `brazier:refused` is dispatched. It is never sent later.

One case no client can rule out: the connection is lost after the event was
sent and before the answer came. The client does not send it again, and the
new connection's model shows whether the server did it.

## Buttons that can be pressed once

```gleam
import brazier/attribute
import brazier/element.{type Element}
import brazier/event
import brazier/html

pub type Msg {
  Saved
}

pub fn save_button() -> Element(Msg) {
  html.button(
    [
      attribute.disable_while_loading(),
      attribute.loading_text("Saving…"),
      event.on_click(Saved),
    ],
    [html.text("Save")],
  )
}
```

- `attribute.disable_while_loading()` ignores the element's clicks or submits
  until the server has answered the last one, and sets
  `aria-disabled="true"`. It does not set `disabled`, which would take the
  keyboard focus away.
- `attribute.loading_text(text)` shows `text` in place of the element's
  content once the answer takes longer than 150 ms. The view's content comes
  back with the answer. Put it on the button, not on the form: a form or a
  field has content that is not a label, and the client refuses it there with
  a `console.error`.

On a form, the form and the button that submitted it are both marked.

These end when the server's `update` has run, not when an effect it started
has finished. For work that goes on after `update`, keep an `Async` in the
Model.

## Work the server takes a while to do

`brazier/async` has one type with the five things such a part of a page can
show:

<!-- docs-check: fragment the definition, from src/brazier/async.gleam -->
```gleam
pub type Async(value, error) {
  NotAsked
  Loading
  Refreshing(value: value)
  Ready(value: value)
  Failed(error: error)
}
```

Keep it in the Model in place of a `loading: Bool` beside a list that may be
empty because it is loading, because it failed or because there is nothing.

```gleam
import brazier/async.{type Async}
import brazier/attribute
import brazier/effect.{type Effect}
import brazier/element.{type Element}
import brazier/html
import gleam/list

pub type Model {
  Model(orders: Async(List(String), String))
}

pub type Msg {
  Reload
  OrdersArrived(Result(List(String), String))
}

pub fn update(model: Model, msg: Msg) -> #(Model, Effect(Msg)) {
  case msg {
    Reload -> #(
      Model(orders: async.load(model.orders)),
      effect.keyed(
        "orders",
        effect.background(fn(dispatch) { dispatch(OrdersArrived(fetch())) }),
      ),
    )
    OrdersArrived(result) -> #(
      Model(orders: async.from_result(result)),
      effect.none(),
    )
  }
}

pub fn view(model: Model) -> Element(Msg) {
  async.view(
    model.orders,
    not_asked: fn() { html.text("") },
    loading: fn() { html.p([attribute.role("status")], [html.text("Loading…")]) },
    failed: fn(reason) { html.p([attribute.role("alert")], [html.text(reason)]) },
    ready: fn(orders, refreshing) {
      html.ul(
        [
          attribute.aria("busy", case refreshing {
            True -> "true"
            False -> "false"
          }),
        ],
        list.map(orders, fn(order) { html.li([], [html.text(order)]) }),
      )
    },
  )
}

// The app's own query.
fn fetch() -> Result(List(String), String) {
  Ok(["first", "second"])
}
```

- `async.load` is what keeps the page still. A value that is there stays, as
  `Refreshing(value)`, while the new one is fetched. Writing `Loading` over it
  empties the page for a moment.
- `async.view` asks for every state, so none is forgotten. A `case` works too.
- `async.map`, `map_error`, `value` and `is_loading` are the rest.

`Async(value, error)` may be a Model field, or a field of any type in the
Model. Both types must be ones the Model can hold.

`gleam run -m brazier/lint` reports a `case` that renders `element.none()` for
`Loading` or `Failed` (`async-state-hidden`): a page that shows nothing while
it loads looks broken, and a failure nobody sees is one nobody can act on.

## Navigation

A link to another page of the app is answered by the server
([ROUTING.md](ROUTING.md)). The old page stays until the new one is there, and
`data-brazier-navigating` is on `<html>` for that time. It ends when the new
page is on the screen, not when the link was sent. With a second click before
the first page came, it ends with the last one.

The link that was clicked has `data-brazier-loading="navigate"`.

## Settings

`brazier.connection` changes how the browser keeps the connection:

```gleam
import brazier
import brazier/connection

pub fn patient(
  app: brazier.App(state, model, local, msg),
) -> brazier.App(state, model, local, msg) {
  brazier.connection(
    app,
    connection.Config(..connection.default_config(), quiet_ms: 1500),
  )
}
```

| Setting | Default | Meaning |
|---------|---------|---------|
| `quiet_ms` | 700 | How long a loss is not shown. 0 shows every loss at once |
| `reconnect_first_ms` | 500 | The wait before the first try. It doubles with each try, and between half and all of it is used |
| `reconnect_max_ms` | 5000 | The longest wait between two tries |
| `connect_timeout_ms` | 10000 | How long a new connection may take to open |
| `heartbeat_ms` | 15000 | How often the client asks the server for a sign of life |
| `heartbeat_timeout_ms` | 8000 | How long the answer may take before the client opens a new connection |

`brazier.start` fails with a `ConfigError` on settings that cannot work: one
that is out of range (at most an hour, and `heartbeat_ms` at least a second), `reconnect_max_ms` below
`reconnect_first_ms`, or a `heartbeat_ms` that is not below the server's
`ws_idle_timeout_ms` ([SECURITY.md](SECURITY.md)).

The short waits are for a lost network or a server that went away. A server
that answers and refuses is tried more slowly, and so is everything in a tab
nobody looks at. A tab that is looked at again, or a browser that is back
online, tries at once. [WIRE_PROTOCOL.md](WIRE_PROTOCOL.md#client-connection-behaviour)
has the exact rules.
