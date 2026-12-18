/// Loading: every wait a page can have, and what Brazier shows for it.
///
/// - an event on its way to the server: `data-brazier-loading` on its
///   button, `attribute.disable_while_loading` and `attribute.loading_text`;
/// - work that takes the server a while: `brazier/async` in the Model;
/// - a navigation: `data-brazier-navigating` on `<html>`;
/// - a lost connection: `data-brazier-connection` on `<html>`, and
///   `attribute.online_only` for what must not be sent late.
import brazier
import brazier/async.{type Async}
import brazier/attribute
import brazier/config
import brazier/effect.{type Effect}
import brazier/element.{type Element}
import brazier/event
import brazier/html
import brazier/router
import gleam/int
import gleam/option
import gleam/uri.{type Uri}

/// The tab icon, inline so the browser does not request `/favicon.ico`, and
/// the CSS that shows the states the client puts on the page.
const head =
  "<link rel=\"icon\" href=\"data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 16 16'><circle cx='8' cy='8' r='7' fill='%236366f1'/></svg>\">
<style>
  body { font: 16px/1.5 system-ui; margin: 0; }
  main { max-width: 640px; margin: 0 auto; padding: 48px 16px 24px; }
  nav { display: flex; gap: 12px; }
  .connection { position: fixed; inset: 0 0 auto; padding: 4px 16px; display: none; background: #fef3c7; color: #78350f; }
  html[data-brazier-connection=reconnecting] .connection.reconnecting,
  html[data-brazier-connection=offline] .connection.offline,
  html[data-brazier-connection=error] .connection.error { display: block; }
  [aria-disabled=true] { opacity: .5; cursor: not-allowed; }
  html[data-brazier-navigating] main { opacity: .6; transition: opacity .15s .15s; }
  .report { min-height: 4.5em; }
  .report [aria-busy=true] { opacity: .6; }
</style>"

pub type Page {
  Home
  About
}

pub type Report {
  Report(number: Int, items: Int)
}

pub type Model {
  Model(page: Page, items: Int, saves: Int, report: Async(Report, String))
}

pub type Msg {
  PageChanged(Page)
  Added
  Deleted
  Saved
  ReportAsked(works: Bool)
  ReportArrived(works: Bool)
}

/// How long a report takes. Real work would be an `effect.background` that
/// asks a database or another server.
const report_ms = 600

fn parse(uri: Uri) -> Result(Page, Nil) {
  case router.segments(uri) {
    [] -> Ok(Home)
    ["about"] -> Ok(About)
    _ -> Error(Nil)
  }
}

fn init(
  _ctx: brazier.Context,
) -> Result(#(Model, Effect(Msg)), brazier.InitError) {
  Ok(#(
    Model(page: Home, items: 3, saves: 0, report: async.NotAsked),
    effect.none(),
  ))
}

pub fn update(model: Model, msg: Msg) -> #(Model, Effect(Msg)) {
  case msg {
    PageChanged(page) -> #(Model(..model, page:), effect.none())
    Added -> #(Model(..model, items: model.items + 1), effect.none())
    Deleted -> #(
      Model(..model, items: int.max(0, model.items - 1)),
      effect.none(),
    )
    Saved -> #(Model(..model, saves: model.saves + 1), effect.none())
    // `async.load` keeps the report on the page while the next one loads.
    ReportAsked(works:) -> #(
      Model(..model, report: async.load(model.report)),
      effect.keyed(
        "report",
        effect.after(report_ms, fn() { ReportArrived(works:) }),
      ),
    )
    ReportArrived(works: True) -> {
      let number = case async.value(model.report) {
        option.Some(report) -> report.number + 1
        option.None -> 1
      }
      #(
        Model(..model, report: async.Ready(Report(number:, items: model.items))),
        effect.none(),
      )
    }
    ReportArrived(works: False) -> #(
      Model(..model, report: async.Failed("The report could not be made.")),
      effect.none(),
    )
  }
}

pub fn view(model: Model) -> Element(Msg) {
  html.main([], [
    html.div([attribute.role("status")], [
      notice("reconnecting", "Reconnecting…"),
      notice("offline", "You are offline."),
      notice("error", "The connection is lost. Load the page again."),
    ]),
    html.nav([], [
      html.a([attribute.href("/")], [html.text("Home")]),
      html.a([attribute.href("/about")], [html.text("About")]),
    ]),
    case model.page {
      Home -> home(model)
      About ->
        html.section([], [
          html.h1([], [html.text("About")]),
          html.p([], [html.text("This page came from the server.")]),
        ])
    },
  ])
}

fn notice(state: String, text: String) -> Element(Msg) {
  html.div([attribute.class("connection " <> state)], [html.text(text)])
}

fn home(model: Model) -> Element(Msg) {
  html.section([], [
    html.h1([], [html.text("Loading")]),
    html.p([attribute.data("testid", "items")], [
      html.text("Items: " <> int.to_string(model.items)),
    ]),
    html.button([attribute.id("add"), event.on_click(Added)], [
      html.text("Add one"),
    ]),
    html.button(
      [
        attribute.id("delete"),
        attribute.online_only(),
        event.on_click(Deleted),
      ],
      [html.text("Delete one")],
    ),
    html.p([attribute.data("testid", "saves")], [
      html.text("Saves: " <> int.to_string(model.saves)),
    ]),
    html.button(
      [
        attribute.id("save"),
        attribute.disable_while_loading(),
        attribute.loading_text("Saving…"),
        event.on_click(Saved),
      ],
      [html.text("Save")],
    ),
    html.h2([], [html.text("Report")]),
    html.div([attribute.id("report"), attribute.class("report")], [
      async.view(
        model.report,
        not_asked: fn() { html.p([], [html.text("No report yet.")]) },
        loading: fn() {
          html.p([attribute.role("status")], [html.text("Making the report…")])
        },
        failed: fn(reason) {
          html.p([attribute.role("alert")], [html.text(reason)])
        },
        ready: report,
      ),
    ]),
    html.button([attribute.id("ask"), event.on_click(ReportAsked(True))], [
      html.text("Make a report"),
    ]),
    html.button(
      [attribute.id("ask-failing"), event.on_click(ReportAsked(False))],
      [html.text("Make one that fails")],
    ),
  ])
}

fn report(report: Report, refreshing: Bool) -> Element(Msg) {
  html.p(
    [
      attribute.aria("busy", case refreshing {
        True -> "true"
        False -> "false"
      }),
    ],
    [
      html.text(
        "Report "
        <> int.to_string(report.number)
        <> ": "
        <> int.to_string(report.items)
        <> " items",
      ),
    ],
  )
}

pub fn main() {
  let assert Ok(secret_key) = config.secret_key()
    as "SECRET_KEY must be set to a private key of at least 32 bytes (config.secret_key logs why it was refused)"
  let assert Ok(Nil) =
    brazier.application(init:, update:, view:)
    |> brazier.with_router(parse:, on_change: PageChanged)
    |> brazier.title(fn(_model) { "Brazier Loading" })
    |> brazier.head_html(head)
    |> brazier.secret_key(secret_key)
    |> brazier.start(8080)
    as "brazier.start failed (it logs the error)"
}
