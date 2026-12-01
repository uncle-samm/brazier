//// The listener binds the address `SecurityLimits.listen_address` (and
//// `ListenerOptions.address`) names, and refuses one that does not parse
//// before anything starts.

import brazier/log_capture
import brazier/transport
import brazier/transport/server
import gleam/option.{None, Some}
import gleam/string

@external(erlang, "brazier_listen_address_test_ffi", "connects")
fn connects(address: String, port: Int) -> Bool

pub fn a_listener_on_loopback_takes_no_other_address_test() {
  let options =
    server.ListenerOptions(
      ..server.default_listener_options(0),
      address: Some("127.0.0.1"),
    )
  let assert Ok(listener) = server.start(options, fn(_socket) { Nil })
  let port = server.get_port(listener)
  assert connects("127.0.0.1", port)
  // Every 127.x address reaches the machine on Linux, so a listener on
  // every interface would take this one too; one bound to 127.0.0.1 does
  // not.
  assert !connects("127.0.0.2", port)
  server.stop(listener)
}

pub fn a_host_name_or_garbage_is_refused_before_anything_starts_test() {
  let refused = fn(address) {
    let options =
      server.ListenerOptions(
        ..server.default_listener_options(0),
        address: Some(address),
      )
    let #(result, _logs) =
      log_capture.capture(fn() { server.start(options, fn(_socket) { Nil }) })
    let assert Error(reason) = result
      as { "listening on " <> address <> " must be refused" }
    assert string.contains(reason, "address must be an IPv4 or IPv6 address")
  }
  refused("localhost")
  refused("127.0.0.256")
  refused("")
}

pub fn the_default_is_every_interface_test() {
  assert transport.default_security_limits().listen_address == None
  assert server.default_listener_options(0).address == None
}
