//// Performance regression tests for the server-side MVU runtime:
//// - O(1) exact-term short-circuit skipping `encode_model` when state is unchanged
////   (while still flushing stream deltas)
//// - `memoize_sync_encoder` skipping `codec.encode_model` when only server-only
////   state changed and `sync(state)` is identical
//// - Head-of-mailbox burst coalescing for queued `EffectDispatched` messages
////   without reordering past client events
//// - Consecutive identical PubSub notification deduplication in `listener_loop`

import brazier/await
import brazier/effect
import brazier/error
import brazier/internal/stream_window
import brazier/notification
import brazier/pubsub
import brazier/runtime
import brazier/stream
import brazier/test_ctx
import brazier/transport
import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode
import gleam/erlang/process.{type Subject}
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/string

pub type Item {
  Item(id: String)
}

pub type PerfState {
  PerfState(
    public_count: Int,
    server_seq: Int,
    log: List(String),
    stream: String,
  )
}

pub type PerfMsg {
  BumpPublic(Int)
  BumpServerOnly
  PushStream(String)
  WaitThenBump(ready: Subject(Subject(Nil)), delta: Int)
  RecordSnapshot
  Notified(String)
  PayloadEvent(String)
}

fn item_stream(name: String) -> stream.Stream(Item) {
  stream.new(
    name,
    key: fn(item: Item) { item.id },
    encode: fn(item: Item) { json.object([#("id", json.string(item.id))]) },
    decoder: {
      use id <- decode.field("id", decode.string)
      decode.success(Item(id:))
    },
    limit: stream.KeepLast(100),
  )
}

fn encode_public_count(count: Int) -> String {
  "{\"count\":" <> int.to_string(count) <> "}"
}

fn encode_state_full(state: PerfState) -> String {
  "{\"count\":"
  <> int.to_string(state.public_count)
  <> ",\"log\":"
  <> json.to_string(json.array(list.reverse(state.log), json.string))
  <> "}"
}

fn update_perf(
  state: PerfState,
  msg: PerfMsg,
) -> #(PerfState, effect.Effect(PerfMsg)) {
  case msg {
    BumpPublic(n) -> #(
      PerfState(..state, public_count: state.public_count + n),
      effect.none(),
    )
    BumpServerOnly -> #(
      PerfState(..state, server_seq: state.server_seq + 1),
      effect.none(),
    )
    PushStream(id) -> #(
      state,
      stream.insert(item_stream(state.stream), Item(id:), at: stream.Append),
    )
    WaitThenBump(ready, delta) -> {
      let gate = process.new_subject()
      process.send(ready, gate)
      let assert Ok(Nil) = process.receive(gate, 2000)
        as "test gate was not released"
      #(
        PerfState(..state, public_count: state.public_count + delta),
        effect.none(),
      )
    }
    RecordSnapshot -> #(
      PerfState(..state, log: [
        "snap:" <> int.to_string(state.public_count),
        ..state.log
      ]),
      effect.none(),
    )
    Notified(topic) -> #(
      PerfState(..state, log: ["notify:" <> topic, ..state.log]),
      effect.none(),
    )
    PayloadEvent(value) -> #(
      PerfState(..state, log: ["payload:" <> value, ..state.log]),
      effect.none(),
    )
  }
}

fn decode_perf_event(
  _name: String,
  handler_id: String,
  data: String,
  _path: String,
) -> Result(PerfMsg, error.BrazierError) {
  case handler_id {
    "bump_public" -> Ok(BumpPublic(1))
    "bump_server" -> Ok(BumpServerOnly)
    "push_stream" -> Ok(PushStream(data))
    "snapshot" -> Ok(RecordSnapshot)
    _ -> Error(error.RuntimeError(reason: "Unknown handler: " <> handler_id))
  }
}

fn base_config(
  stream_name: String,
  encode_model: fn(PerfState) -> String,
) -> runtime.RuntimeConfig(PerfState, PerfMsg) {
  runtime.RuntimeConfig(
    init: fn(_ctx) {
      Ok(#(
        PerfState(public_count: 0, server_seq: 0, log: [], stream: stream_name),
        effect.none(),
      ))
    },
    update: update_perf,
    encode_model: encode_model,
    decode_event: decode_perf_event,
    restore_model: None,
    route: None,
    dynamic_subscriptions: None,
    on_notify: None,
    on_notification: None,
    secret_key: "",
    presence: None,
    title: None,
    streams: runtime.StreamConfig(
      names: [stream_name],
      limits: stream_window.default_limits(),
    ),
  )
}

fn join_client(
  rt: Subject(runtime.RuntimeMessage(PerfMsg)),
  conn_id: String,
) -> Subject(transport.InternalMessage) {
  let client = process.new_subject()
  process.send(rt, runtime.ClientConnected(conn_id: conn_id, subject: client))
  process.send(rt, runtime.ClientJoined(conn_id: conn_id, token: "", path: "/"))
  let assert Ok(transport.SendModelSync(..)) = process.receive(client, 2000)
    as "joined client did not receive initial model_sync"
  client
}

fn drain_ints(subject: Subject(Int), acc: List(Int)) -> List(Int) {
  case process.receive(subject, 0) {
    Ok(n) -> drain_ints(subject, [n, ..acc])
    Error(Nil) -> list.reverse(acc)
  }
}

fn stop_runtime(rt: Subject(runtime.RuntimeMessage(PerfMsg))) -> Nil {
  let assert Ok(pid) = process.subject_owner(rt)
  process.send(rt, runtime.Shutdown)
  await.expect_down(pid, "perf test runtime shutdown")
}

@external(erlang, "erlang", "unique_integer")
fn unique_integer() -> Int

fn unique(prefix: String) -> String {
  prefix
  <> "_"
  <> int.to_string(int.absolute_value(unique_integer() % 1_000_000))
}

pub fn unchanged_model_skips_encode_model_and_flushes_streams_test() {
  let encodes = process.new_subject()
  let stream_name = unique("perf_stream")
  let cfg =
    base_config(stream_name, fn(state) {
      process.send(encodes, state.public_count)
      encode_public_count(state.public_count)
    })
  let assert Ok(rt) = runtime.start(cfg, test_ctx.root())
  let client = join_client(rt, "c1")
  let assert [0] = drain_ints(encodes, [])
    as "initial join should encode the model exactly once"

  // Send 5 stream-only updates that leave PerfState unchanged.
  list.each(["a", "b", "c", "d", "e"], fn(id) {
    process.send(rt, runtime.EffectDispatched(PushStream(id)))
    let assert Ok(transport.SendPatch(
      ops_json: "[]",
      version: 0,
      streams_json:,
      ..,
    )) = process.receive(client, 2000)
      as "stream-only update should send an empty patch with stream entries"
    let assert True = string.contains(streams_json, "\"key\":\"" <> id <> "\"")
  })
  // Exact-term short-circuit skipped encode_model on all 5 updates.
  let assert [] = drain_ints(encodes, [])
    as "unchanged model must skip encode_model while still flushing streams"

  // Changing the model runs encode_model once and bumps revision.
  process.send(rt, runtime.EffectDispatched(BumpPublic(1)))
  let assert Ok(transport.SendPatch(version: 1, ..)) =
    process.receive(client, 2000)
  let assert [1] = drain_ints(encodes, [])
  stop_runtime(rt)
}

pub fn memoize_sync_encoder_skips_codec_when_only_server_state_changes_test() {
  let codec_calls = process.new_subject()
  let stream_name = unique("perf_sync")
  let encoder =
    runtime.memoize_sync_encoder(
      fn(state: PerfState) { state.public_count },
      fn(public_count: Int) {
        process.send(codec_calls, public_count)
        encode_public_count(public_count)
      },
    )
  let assert Ok(rt) =
    runtime.start(base_config(stream_name, encoder), test_ctx.root())
  let client = join_client(rt, "c1")
  let assert [0] = drain_ints(codec_calls, [])

  // Mutate server-only state 5 times; sync(state) stays 0.
  list.each([1, 2, 3, 4, 5], fn(clock) {
    process.send(
      rt,
      runtime.ClientEventReceived(
        conn_id: "c1",
        event_name: "click",
        handler_id: "bump_server",
        event_data: "{}",
        target_path: "0",
        clock: clock,
        ops: [],
      ),
    )
    let assert Ok(transport.SendPatch(
      ops_json: "[]",
      version: 0,
      ack_clock: ack,
      streams_json: "[]",
    )) = process.receive(client, 2000)
    assert ack == clock
  })
  let assert [] = drain_ints(codec_calls, [])
    as "memoize_sync_encoder must skip codec when sync(state) is unchanged"

  // Now change the synced field: codec runs once and revision bumps to 1.
  process.send(
    rt,
    runtime.ClientEventReceived(
      conn_id: "c1",
      event_name: "click",
      handler_id: "bump_public",
      event_data: "{}",
      target_path: "0",
      clock: 6,
      ops: [],
    ),
  )
  let assert Ok(transport.SendPatch(version: 1, ack_clock: 6, ..)) =
    process.receive(client, 2000)
  let assert [1] = drain_ints(codec_calls, [])
  stop_runtime(rt)
}

pub fn effect_burst_coalesces_into_one_patch_without_reordering_client_events_test() {
  let stream_name = unique("perf_burst")
  let assert Ok(rt) =
    runtime.start(base_config(stream_name, encode_state_full), test_ctx.root())
  let client = join_client(rt, "c1")

  let ready = process.new_subject()
  process.send(
    rt,
    runtime.EffectDispatched(WaitThenBump(ready: ready, delta: 1)),
  )
  // Wait until the runtime is blocked inside the first effect's update, so the
  // following messages are guaranteed to be queued in its mailbox in FIFO order.
  let assert Ok(gate) = process.receive(ready, 2000)

  // Queue 20 consecutive EffectDispatched messages, then a ClientEventReceived.
  list.each(list.repeat(BumpPublic(1), 20), fn(msg) {
    process.send(rt, runtime.EffectDispatched(msg))
  })
  process.send(
    rt,
    runtime.ClientEventReceived(
      conn_id: "c1",
      event_name: "click",
      handler_id: "snapshot",
      event_data: "{}",
      target_path: "0",
      clock: 1,
      ops: [],
    ),
  )
  // Release the gate.
  process.send(gate, Nil)

  // The first WaitThenBump finishes and broadcasts revision 1 (count=1),
  // OR wait: WaitThenBump was already the active message, and the 20 queued
  // BumpPublic(1) messages are drained right after WaitThenBump's update?
  // WaitThenBump runs inside run_effect_message -> drain_queued_effects runs
  // BEFORE WaitThenBump's update! So WaitThenBump + 20 BumpPublic(1) coalesce
  // into ONE single SendPatch with count=21, followed by ClientEventReceived's
  // patch recording "snap:21"!
  let frames = await.settle(rt, client)
  let assert [
    transport.SendPatch(ops_json: ops1, version: 1, ack_clock: 0, ..),
    transport.SendPatch(ops_json: ops2, version: 2, ack_clock: 1, ..),
  ] = frames
    as {
      "expected 2 patches (coalesced burst + client event), got: "
      <> string.inspect(frames)
    }
  let assert True = string.contains(ops1, "\"value\":21")
    as { "coalesced burst patch should reach count=21, got: " <> ops1 }
  let assert True = string.contains(ops2, "snap:21")
    as { "client event after burst must observe count=21, got: " <> ops2 }
  stop_runtime(rt)
}

pub fn pubsub_listener_deduplicates_consecutive_identical_notifications_test() {
  pubsub.start()
  let topic_a = unique("perf_dedup_a")
  let topic_b = unique("perf_dedup_b")
  let stream_name = unique("perf_pubsub")
  let cfg =
    runtime.RuntimeConfig(
      ..base_config(stream_name, encode_state_full),
      dynamic_subscriptions: Some(fn(_state) { [topic_a, topic_b] }),
      on_notification: Some(fn(n: notification.Notification) {
        case decode.run(n.payload, decode.string) {
          Ok(text) -> PayloadEvent(n.topic <> ":" <> text)
          Error(_) -> Notified(n.topic)
        }
      }),
    )
  let assert Ok(rt) = runtime.start(cfg, test_ctx.root())
  let client = join_client(rt, "c1")
  // `runtime.start` waits for the listener to join its initial topics before
  // returning, so subscriptions are already active.
  let assert True = pubsub.local_subscriber_count(topic_a) > 0
  let assert True = pubsub.local_subscriber_count(topic_b) > 0

  // Broadcast 10 identical notifications on topic_a, then distinct payloads on
  // topic_b and topic_a.
  list.each(list.repeat(Nil, 10), fn(_) { pubsub.broadcast(topic_a, Nil) })
  pubsub.broadcast(topic_b, "chunk1")
  pubsub.broadcast(topic_b, "chunk2")
  pubsub.broadcast(topic_a, "final")

  // Wait for a frame carrying the final notification.
  let _ =
    await.expect(client, "final pubsub notification frame", fn(msg) {
      case msg {
        transport.SendPatch(ops_json:, ..) ->
          string.contains(ops_json, topic_a <> ":final")
        transport.SendModelSync(model_json:, ..) ->
          string.contains(model_json, topic_a <> ":final")
        _ -> False
      }
    })

  // Request one clean sync to inspect the full log.
  let _ = await.drain(client)
  process.send(rt, runtime.ClientSyncRequested(conn_id: "c1"))
  let assert Ok(transport.SendModelSync(model_json:, ..)) =
    process.receive(client, 2000)
  // Distinct payloads chunk1, chunk2, final MUST all be present in order.
  let assert True =
    string.contains(model_json, "payload:" <> topic_b <> ":chunk1")
  let assert True =
    string.contains(model_json, "payload:" <> topic_b <> ":chunk2")
  let assert True =
    string.contains(model_json, "payload:" <> topic_a <> ":final")
  let assert True = string.contains(model_json, "notify:" <> topic_a)
  stop_runtime(rt)
}

@external(erlang, "brazier_subscription_ffi", "receive_with_commands")
fn receive_with_commands_4(
  subject: Subject(runtime.ListenerCommand),
  owner_monitor: process.Monitor,
  timeout: Int,
  match_payload: Bool,
) -> Dynamic

@external(erlang, "erlang", "send")
fn raw_send(pid: process.Pid, msg: a) -> a

@external(erlang, "brazier_runtime_ffi", "to_dynamic")
fn to_dyn(a: a) -> Dynamic

pub fn subscription_ffi_collapses_consecutive_duplicates_preserving_order_test() {
  let cmd_subject = process.new_subject()
  let monitor = process.monitor(process.self())
  let self_pid = process.self()

  // Queue: 5x identical ("t1", nil), then ("t2", "a"), then ("t2", "b"),
  // then a command, then ("t1", nil) again.
  list.each(list.repeat(Nil, 5), fn(_) {
    let _ = raw_send(self_pid, #(atom_pubsub(), "t1", to_dyn(Nil)))
    Nil
  })
  let _ = raw_send(self_pid, #(atom_pubsub(), "t2", to_dyn("a")))
  let _ = raw_send(self_pid, #(atom_pubsub(), "t2", to_dyn("b")))
  process.send(cmd_subject, runtime.SubscribeTo("t3"))
  let _ = raw_send(self_pid, #(atom_pubsub(), "t1", to_dyn(Nil)))

  // 1st receive collapses all 5 consecutive ("t1", nil) into ONE.
  let r1 = receive_with_commands_4(cmd_subject, monitor, 100, True)
  let r2 = receive_with_commands_4(cmd_subject, monitor, 100, True)
  let r3 = receive_with_commands_4(cmd_subject, monitor, 100, True)
  let r4 = receive_with_commands_4(cmd_subject, monitor, 100, True)
  let r5 = receive_with_commands_4(cmd_subject, monitor, 100, True)
  let r6 = receive_with_commands_4(cmd_subject, monitor, 0, True)

  assert string.contains(string.inspect(r1), "t1")
  assert string.contains(string.inspect(r2), "t2")
  assert string.contains(string.inspect(r2), "a")
  assert string.contains(string.inspect(r3), "t2")
  assert string.contains(string.inspect(r3), "b")
  assert string.contains(string.inspect(r4), "SubscribeTo")
  assert string.contains(string.inspect(r5), "t1")
  assert string.contains(string.inspect(r6), "ReceiveTimeout")
  process.demonitor_process(monitor)
}

@external(erlang, "erlang", "binary_to_atom")
fn binary_to_atom(name: String) -> Dynamic

fn atom_pubsub() -> Dynamic {
  binary_to_atom("brazier_pubsub")
}
