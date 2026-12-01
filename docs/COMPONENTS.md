# Components

Brazier has no component type. A reusable piece of UI is a plain Gleam module with its own `Model`, `Msg`, `update` and `view`, nested inside a parent the way Elm and Lustre nest modules:

- the parent keeps the child's model in a field of its own model;
- the parent has one message constructor that wraps the child's messages;
- the parent's `view` wraps the child's view with `element.map`;
- the parent's `update` forwards the wrapped message and wraps the child's effects with `effect.map`.

The child's state lives in the parent's state, so it is synced, kept on the server, or both, exactly like the rest of the parent's state. The runtime does not own child state. Stateful, runtime-owned live components (LiveView's `live_component`) are not supported.

## The child module

<!-- docs-check: module my_app/counter -->
```gleam
// src/my_app/counter.gleam
import brazier/effect.{type Effect}
import brazier/element.{type Element}
import brazier/event
import brazier/html
import gleam/int

pub type Model {
  Model(count: Int)
}

pub type Msg {
  Increment
  Decrement
}

pub fn init() -> Model {
  Model(count: 0)
}

pub fn update(model: Model, msg: Msg) -> #(Model, Effect(Msg)) {
  case msg {
    Increment -> #(Model(count: model.count + 1), effect.none())
    Decrement -> #(Model(count: model.count - 1), effect.none())
  }
}

pub fn view(model: Model) -> Element(Msg) {
  html.div([], [
    html.button([event.on_click(Decrement)], [html.text("-")]),
    html.text(int.to_string(model.count)),
    html.button([event.on_click(Increment)], [html.text("+")]),
  ])
}
```

A child used from a `brazier.simple` app has `update: fn(Model, Msg) -> Model` instead, and the parent calls it without `effect.map`.

## Nesting it in a parent

<!-- docs-check: module my_app -->
```gleam
// src/my_app.gleam
import brazier
import brazier/effect.{type Effect}
import brazier/element.{type Element}
import brazier/html
import my_app/counter

pub type Model {
  Model(left: counter.Model, right: counter.Model)
}

pub type Msg {
  LeftMsg(counter.Msg)
  RightMsg(counter.Msg)
}

pub fn init(_ctx: brazier.Context) -> Result(#(Model, Effect(Msg)), brazier.InitError) {
  Ok(#(Model(left: counter.init(), right: counter.init()), effect.none()))
}

pub fn update(model: Model, msg: Msg) -> #(Model, Effect(Msg)) {
  case msg {
    LeftMsg(child_msg) -> {
      let #(left, eff) = counter.update(model.left, child_msg)
      #(Model(..model, left: left), effect.map(eff, LeftMsg))
    }
    RightMsg(child_msg) -> {
      let #(right, eff) = counter.update(model.right, child_msg)
      #(Model(..model, right: right), effect.map(eff, RightMsg))
    }
  }
}

pub fn view(model: Model) -> Element(Msg) {
  html.div([], [
    element.map(counter.view(model.left), LeftMsg),
    element.map(counter.view(model.right), RightMsg),
  ])
}

pub fn main() {
  brazier.application(init:, update:, view:)
  |> brazier.start(8080)
}
```

`element.map` rewrites every event handler in the child's tree, so a click on the left `+` button reaches the parent's `update` as `LeftMsg(counter.Increment)`. `attribute.map` does the same for a single attribute. `effect.map` wraps every message the child's effect dispatches, including messages from timers and background work, so `effect.after(1000, fn() { counter.Increment })` returned by the child arrives as `LeftMsg(counter.Increment)`.

## What the build does with child modules

The build follows references from `view` (see `docs/ARCHITECTURE.md`). The child's `view`, and its `Msg` and `Model` types, are compiled into the client bundle because the parent's `view` reaches them. The child's `update` is compiled only for a `brazier.simple` app.

The server accepts a child message only when the constructors that build it are reachable from `view`. `element.map(counter.view(model.left), LeftMsg)` counts as a use of `LeftMsg`, and `event.on_click(Increment)` inside `counter.view` counts as a use of `counter.Increment`. A child message that only an effect produces (for example a `Loaded(data)` dispatched by `effect.from`) is never accepted from the browser.

## Communicating with the parent

A child that needs to tell its parent something returns that information from `update` instead of sending a message upwards. Lustre and Elm use the same pattern:

<!-- docs-check: wrap
import brazier/effect.{type Effect}

pub type Model {
  Model(draft: String)
}

pub type Msg {
  Typed(String)
  Submit
}

{{block}}
-->
```gleam
pub type OutMsg {
  Submitted(String)
}

pub fn update(model: Model, msg: Msg) -> #(Model, Effect(Msg), List(OutMsg)) {
  case msg {
    Typed(text) -> #(Model(draft: text), effect.none(), [])
    Submit -> #(Model(draft: ""), effect.none(), [Submitted(model.draft)])
  }
}
```

The parent pattern-matches the returned list in its own `update`.

## Splitting a large app by page

A small app keeps one `Model`, one `Msg` and one `update`. Past a few pages that one `update` grows into thousands of lines, every message type sits in one list, and every page's state lives for the whole session. Split it the way the nesting above does, with one module per page:

- each page module has its own `Model`, `Msg`, `init`, `update` and `view`;
- data every page reads (what the server knows, the signed-in user) stays in the root model and is passed to the page's `update` and `view` as an argument; the page does not keep a copy;
- the root model holds the open page as one variant of a `Page` type, so a page's state starts with `init` when it opens and is dropped when another page opens;
- the root `Msg` has one constructor per page that wraps that page's messages.

`examples/routed` is a small app built this way. A page module:

<!-- docs-check: module my_app/pages/repos -->
```gleam
// src/my_app/pages/repos.gleam
import brazier/attribute
import brazier/effect.{type Effect}
import brazier/element.{type Element}
import brazier/event
import brazier/html
import gleam/list
import gleam/string

/// What this page keeps while it is open: the search box.
pub type Model {
  Model(query: String)
}

pub type Msg {
  Searched(String)
}

pub fn init() -> #(Model, Effect(Msg)) {
  #(Model(query: ""), effect.none())
}

pub fn update(_model: Model, msg: Msg) -> #(Model, Effect(Msg)) {
  case msg {
    Searched(query) -> #(Model(query:), effect.none())
  }
}

/// `repos` is the root's shared data: the page reads it and keeps no copy.
pub fn view(model: Model, repos: List(String)) -> Element(Msg) {
  html.section([], [
    html.input([
      attribute.value(model.query),
      event.on_input(Searched),
      attribute.placeholder("Search"),
    ]),
    html.ul(
      [],
      list.filter(repos, string.contains(_, model.query))
        |> list.map(fn(name) { html.li([], [html.text(name)]) }),
    ),
  ])
}
```

The root routes, holds the shared data and the open page, and forwards each page's messages only while that page is open:

<!-- docs-check: module my_app/pages/settings -->
```gleam
// src/my_app/pages/settings.gleam
import brazier/effect.{type Effect}
import brazier/element.{type Element}
import brazier/event
import brazier/html

pub type Model {
  Model(saved: Bool)
}

pub type Msg {
  Saved
}

pub fn init() -> #(Model, Effect(Msg)) {
  #(Model(saved: False), effect.none())
}

pub fn update(_model: Model, msg: Msg) -> #(Model, Effect(Msg)) {
  case msg {
    Saved -> #(Model(saved: True), effect.none())
  }
}

pub fn view(model: Model) -> Element(Msg) {
  html.section([], [
    html.button([event.on_click(Saved)], [html.text("Save")]),
    case model.saved {
      True -> html.p([], [html.text("Saved")])
      False -> element.none()
    },
  ])
}
```

<!-- docs-check: module my_app/root -->
```gleam
// src/my_app/root.gleam
import brazier
import brazier/effect.{type Effect}
import brazier/element.{type Element}
import brazier/html
import brazier/router
import gleam/uri.{type Uri}
import my_app/pages/repos
import my_app/pages/settings

pub type Route {
  ReposRoute
  SettingsRoute
}

/// The open page and its state. Leaving a page drops its state.
pub type Page {
  ReposPage(repos.Model)
  SettingsPage(settings.Model)
}

pub type Model {
  /// `repos` is shared: every page that needs it gets it from here.
  Model(repos: List(String), page: Page)
}

pub type Msg {
  RouteChanged(Route)
  ReposMsg(repos.Msg)
  SettingsMsg(settings.Msg)
}

fn parse(uri: Uri) -> Result(Route, Nil) {
  case router.segments(uri) {
    [] -> Ok(ReposRoute)
    ["settings"] -> Ok(SettingsRoute)
    _ -> Error(Nil)
  }
}

pub fn init(_ctx: brazier.Context) -> Result(#(Model, Effect(Msg)), brazier.InitError) {
  let #(page, _) = repos.init()
  Ok(#(Model(repos: ["brazier", "modorra"], page: ReposPage(page)), effect.none()))
}

pub fn update(model: Model, msg: Msg) -> #(Model, Effect(Msg)) {
  case msg, model.page {
    RouteChanged(ReposRoute), _ -> {
      let #(page, eff) = repos.init()
      #(Model(..model, page: ReposPage(page)), effect.map(eff, ReposMsg))
    }
    RouteChanged(SettingsRoute), _ -> {
      let #(page, eff) = settings.init()
      #(Model(..model, page: SettingsPage(page)), effect.map(eff, SettingsMsg))
    }
    ReposMsg(page_msg), ReposPage(page) -> {
      let #(page, eff) = repos.update(page, page_msg)
      #(Model(..model, page: ReposPage(page)), effect.map(eff, ReposMsg))
    }
    SettingsMsg(page_msg), SettingsPage(page) -> {
      let #(page, eff) = settings.update(page, page_msg)
      #(Model(..model, page: SettingsPage(page)), effect.map(eff, SettingsMsg))
    }
    // A message for a page that is no longer open (sent just before a
    // navigation) has nothing to change.
    ReposMsg(_), _ | SettingsMsg(_), _ -> #(model, effect.none())
  }
}

pub fn view(model: Model) -> Element(Msg) {
  html.main([], [
    case model.page {
      ReposPage(page) -> repos.view(page, model.repos) |> element.map(ReposMsg)
      SettingsPage(page) -> settings.view(page) |> element.map(SettingsMsg)
    },
  ])
}

pub fn main() {
  brazier.application(init:, update:, view:)
  |> brazier.with_router(parse:, on_change: RouteChanged)
  |> brazier.start(8080)
}
```

The root's `update` stays one short case per page however large the pages grow, and each page's tests call its own `update` and `view` with the shared data they need.

## Migrating from `brazier/component`

| Old | New |
|---|---|
| `component.new(init, update, view, to_parent)` | a module with `init`, `update` and `view` |
| `component.render(comp, model)` | `element.map(child.view(model), ToParent)` |
| `component.update_component(comp, model, msg)` | `child.update(model, msg)` plus `effect.map(eff, ToParent)` |
| `component.map_node(node, f)` | `element.map(element, f)` |

`test/brazier/child_module_test.gleam` runs this pattern through the runtime.
