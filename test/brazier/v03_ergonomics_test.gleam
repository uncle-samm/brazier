import brazier/app_config_fixture
import brazier/application
import brazier/attribute
import brazier/build/program
import brazier/effect
import brazier/element
import brazier/error
import brazier/html
import brazier/log
import brazier/pubsub
import gleam/erlang/process
import gleam/list
import gleam/option.{None, Some}
import gleam/otp/static_supervisor as supervisor
import gleam/result
import gleam/string

pub fn effect_cancel_key_cancels_keyed_timer_and_generation_test() {
  let _ = effect.stop_owned()
  let key = "v03_cancel_key_poll"
  let eff = effect.keyed(key, effect.after(5000, fn() { "fired" }))
  let _ = effect.perform_tracked(eff, fn(_) { Nil }, fn(_, _, _) { Nil })
  assert effect.pending_after_timers() == 1
  assert effect.is_current_key_generation(key, 1)

  let _ =
    effect.perform_tracked(effect.cancel_key(key), fn(_) { Nil }, fn(_, _, _) {
      Nil
    })
  assert effect.pending_after_timers() == 0
  assert !effect.is_current_key_generation(key, 1)
}

pub fn effect_background_propagates_log_context_test() {
  let _ = effect.stop_owned()
  log.forget(["v03_user", "v03_session"])
  log.context([#("v03_user", "sam"), #("v03_session", "abc123")])
  let expected = log.current_context()
  let reply = process.new_subject()
  let eff =
    effect.background(fn(_dispatch) {
      process.send(reply, log.current_context())
    })
  let _ = effect.perform_tracked(eff, fn(_) { Nil }, fn(_, _, _) { Nil })
  log.forget(["v03_user", "v03_session"])
  let assert Ok(worker_ctx) = process.receive(reply, 2000)
  assert worker_ctx == expected
  assert list.contains(worker_ctx, #("v03_user", "sam"))
  assert list.contains(worker_ctx, #("v03_session", "abc123"))
  let _ = effect.stop_owned()
}

pub fn new_html_attributes_render_expected_html_test() {
  let input_html =
    html.input([
      attribute.autocomplete("off"),
      attribute.autocapitalize("none"),
      attribute.inputmode("email"),
      attribute.maxlength(120),
      attribute.minlength(3),
      attribute.spellcheck(False),
    ])
    |> element.to_string
  assert string.contains(input_html, "autocomplete=\"off\"")
  assert string.contains(input_html, "autocapitalize=\"none\"")
  assert string.contains(input_html, "inputmode=\"email\"")
  assert string.contains(input_html, "maxlength=\"120\"")
  assert string.contains(input_html, "minlength=\"3\"")
  assert string.contains(input_html, "spellcheck=\"false\"")

  let details_open =
    html.details([attribute.open(True)], []) |> element.to_string
  let details_closed =
    html.details([attribute.open(False)], []) |> element.to_string
  assert string.contains(details_open, " open")
  assert !string.contains(details_closed, " open")
}

pub fn esbuild_command_respects_override_test() {
  let args = ["entry.mjs", "--bundle"]
  assert program.esbuild_command(None, args)
    == #("npx", ["--yes", program.esbuild, "entry.mjs", "--bundle"])
  assert program.esbuild_command(Some("   "), args)
    == #("npx", ["--yes", program.esbuild, "entry.mjs", "--bundle"])
  assert program.esbuild_command(Some(" /usr/local/bin/esbuild "), args)
    == #("/usr/local/bin/esbuild", ["entry.mjs", "--bundle"])
}

pub fn application_supervised_validates_config_and_embeds_in_supervisor_test() {
  let base =
    app_config_fixture.new(
      port: 0,
      init: fn(_ctx) { Ok(#(0, effect.none())) },
      update: fn(state, _msg) { #(state, effect.none()) },
      view: fn(_state) { html.div([], []) },
      encode_model: fn(_state) { "{}" },
      decode_event: fn(_, _, _, _) { Error(error.CodecError("unused", "")) },
    )

  // Invalid secret key fails immediately before creating a child spec.
  let assert Error(error.ConfigError(_)) =
    application.supervised(application.AppConfig(..base, secret_key: "short"))

  // If no global PubSub is running in this test VM, start under a parent
  // supervisor and verify PubSub is up and shuts down cleanly.
  case pubsub.running_config() {
    Ok(_) -> Nil
    Error(_) -> {
      let assert Ok(child) = application.supervised(base)
      let assert Ok(parent) =
        supervisor.new(supervisor.OneForOne)
        |> supervisor.add(child)
        |> supervisor.start
      assert result.is_ok(pubsub.running_config())
      process.send_exit(parent.pid)
      // Wait for the parent supervisor to stop its children cleanly.
      let monitor = process.monitor(parent.pid)
      let _ =
        process.new_selector()
        |> process.select_specific_monitor(monitor, fn(down) { down })
        |> process.selector_receive(5000)
      Nil
    }
  }
}
