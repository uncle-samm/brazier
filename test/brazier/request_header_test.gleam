//// `brazier.request_header`: a header of the request that started the
//// session, read from `init`.

import brazier
import brazier/internal/context
import gleam/option
import gleam/uri

fn ctx() -> context.Context {
  context.new(
    uri: uri.Uri(..uri.empty, path: "/", host: option.Some("localhost")),
    cookies: [],
    is_connected: True,
    session_id: Error(Nil),
  )
}

pub fn a_context_has_no_headers_until_given_test() {
  let assert Error(Nil) = brazier.request_header(ctx(), "x-forwarded-user")
}

pub fn the_first_header_of_a_name_is_read_test() {
  let with =
    context.with_headers(ctx(), [
      #("x-forwarded-user", "sam"),
      #("accept", "*/*"),
      #("x-forwarded-user", "mallory"),
    ])
  let assert Ok("sam") = brazier.request_header(with, "x-forwarded-user")
  let assert Error(Nil) = brazier.request_header(with, "X-Forwarded-User")
    as "names are lowercase, as gleam/http keeps them"
}
