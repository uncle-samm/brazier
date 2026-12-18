/// A value that arrives later: what to show before it is asked for, while it
/// loads, when it is there, while it loads again, and when it fails.
///
/// Keep an `Async` in the Model instead of a `Bool` beside an `Option`. The
/// five cases are the five things a page can show, so a `case` over it, or
/// `view`, cannot forget one:
///
/// ```gleam
/// pub type Model {
///   Model(report: Async(Report, String))
/// }
///
/// Reload -> #(Model(report: async.load(model.report)), fetch_report())
/// GotReport(result) -> #(Model(report: async.from_result(result)), effect.none())
/// ```
///
/// `load` is what keeps a page still: a value that is there stays visible,
/// as `Refreshing(value)`, while the new one is fetched. Setting `Loading`
/// by hand throws it away and the page flashes.
///
/// Reference: Elm's `RemoteData` (krisajenkins/remotedata), and LiveView's
/// `AsyncResult`, whose `loading/1` keeps the last result.
///
/// `Async(value, error)` can be a Model field or a field of any type the
/// Model holds. The generated codecs send it like a custom type.
import gleam/option.{type Option, None, Some}

pub type Async(value, error) {
  /// Nobody has asked for the value.
  NotAsked
  /// Asked for, and there is nothing to show yet.
  Loading
  /// There is a value, and a newer one is on its way. Show `value`.
  Refreshing(value: value)
  /// The value is there.
  Ready(value: value)
  /// The last request failed.
  Failed(error: error)
}

/// The state once a request starts: `Refreshing` when there is a value to
/// keep showing, `Loading` when there is none.
pub fn load(async: Async(value, error)) -> Async(value, error) {
  case async {
    Ready(value:) | Refreshing(value:) -> Refreshing(value:)
    NotAsked | Loading | Failed(_) -> Loading
  }
}

/// The state once a request ends.
pub fn from_result(result: Result(value, error)) -> Async(value, error) {
  case result {
    Ok(value) -> Ready(value:)
    Error(error) -> Failed(error:)
  }
}

/// Change the value, if there is one. A refreshing value stays refreshing.
pub fn map(async: Async(a, error), f: fn(a) -> b) -> Async(b, error) {
  case async {
    NotAsked -> NotAsked
    Loading -> Loading
    Refreshing(value:) -> Refreshing(value: f(value))
    Ready(value:) -> Ready(value: f(value))
    Failed(error:) -> Failed(error:)
  }
}

/// Change the error, if there is one.
pub fn map_error(async: Async(value, a), f: fn(a) -> b) -> Async(value, b) {
  case async {
    NotAsked -> NotAsked
    Loading -> Loading
    Refreshing(value:) -> Refreshing(value:)
    Ready(value:) -> Ready(value:)
    Failed(error:) -> Failed(error: f(error))
  }
}

/// The value there is to show, refreshing or not.
pub fn value(async: Async(value, error)) -> Option(value) {
  case async {
    Refreshing(value:) | Ready(value:) -> Some(value)
    NotAsked | Loading | Failed(_) -> None
  }
}

/// Whether a request is under way: the first one or a refresh.
pub fn is_loading(async: Async(value, error)) -> Bool {
  case async {
    Loading | Refreshing(_) -> True
    NotAsked | Ready(_) | Failed(_) -> False
  }
}

/// Render every state, with no way to leave one out. `ready` renders the
/// value and is told whether a newer one is on its way, so the same view is
/// used for both and nothing jumps when a refresh starts or ends:
///
/// ```gleam
/// async.view(
///   model.report,
///   not_asked: fn() { html.text("No report yet.") },
///   loading: fn() { html.p([attribute.role("status")], [html.text("Loading…")]) },
///   failed: fn(reason) { html.p([attribute.role("alert")], [html.text(reason)]) },
///   ready: fn(report, refreshing) {
///     html.section([attribute.aria("busy", case refreshing {
///       True -> "true"
///       False -> "false"
///     })], [report_table(report)])
///   },
/// )
/// ```
pub fn view(
  async: Async(value, error),
  not_asked not_asked: fn() -> view,
  loading loading: fn() -> view,
  failed failed: fn(error) -> view,
  ready ready: fn(value, Bool) -> view,
) -> view {
  case async {
    NotAsked -> not_asked()
    Loading -> loading()
    Refreshing(value:) -> ready(value, True)
    Ready(value:) -> ready(value, False)
    Failed(error:) -> failed(error)
  }
}
