-module(brazier_runtime_ffi).
-export([
    store_navigation_targets/1, get_navigation_targets/0,
    try_load_codec_encoder/0, try_load_codec_decoder/0,
    try_load_codec_event_decoder/0,
    try_load_codec_stream_names/0,
    message_queue_len/1,
    event_label/1,
    run_guarded/1,
    guard_handler/2,
    describe_exit/1,
    exit_like/1,
    terms_equal/2,
    to_dynamic/1,
    enable_sync_encoder_cache/0,
    clear_sync_encoder_cache/0,
    memoize_sync_encoder/2,
    drain_queued_effects/2
]).

%% The depth a crash or exit reason is printed to in telemetry metadata and
%% logs, so a huge term (a model in a badmatch) stays bounded.
-define(REASON_DEPTH, 30).

%% Run the runtime's message handler. A crash (error, exit or throw) is
%% reported to OnCrash with its class and a bounded description, then
%% raised again unchanged, so the runtime still dies with the original
%% reason and stacktrace (gen_server runs terminate/2 for a callback that
%% raises the same way, then exits with the reason).
guard_handler(Run, OnCrash) ->
    try Run()
    catch
        Class:Reason:Stacktrace ->
            report_crash(OnCrash, Class, Reason),
            erlang:raise(Class, Reason, Stacktrace)
    end.

%% A report that fails is logged and the original crash still propagates:
%% the report must never replace the reason the runtime dies with.
report_crash(OnCrash, Class, Reason) ->
    Description = describe(Reason),
    try
        OnCrash(atom_to_binary(Class, utf8), Description)
    catch
        ReportClass:ReportReason:ReportStacktrace ->
            brazier_log_ffi:error(<<"brazier.runtime">>,
                "Reporting the runtime crash ~ts:~ts failed: ~p:~0tP~n~p",
                [Class, Description, ReportClass, ReportReason, ?REASON_DEPTH,
                 ReportStacktrace])
    end.

%% A trapped exit's reason, as gleam/erlang/process.ExitReason, described
%% for telemetry and the log.
describe_exit(killed) -> <<"killed">>;
describe_exit({abnormal, Reason}) -> describe(Reason).

%% Exit the calling process with the reason a linked process exited with,
%% so the runtime's own links see the same reason. A normal exit is not
%% passed here (a normal exit of a linked process does not stop the
%% runtime), so `normal` crashes with function_clause.
exit_like(killed) -> exit(killed);
exit_like({abnormal, Reason}) -> exit(Reason).

describe(Reason) ->
    unicode:characters_to_binary(io_lib:format("~0tP", [Reason, ?REASON_DEPTH])).

%% Run Fun in the calling process. A crash (error, exit or throw) is returned
%% as {error, {<<"Class:Reason">>, <<"Stacktrace">>}}, so the caller can
%% answer it (close the socket with 1011) instead of dying. The caller logs
%% it once, with the session's context (brazier/runtime.mount).
run_guarded(Fun) ->
    try Fun() of
        Result -> {ok, Result}
    catch
        Class:Reason:Stacktrace ->
            {error, {unicode:characters_to_binary(io_lib:format("~p:~p", [Class, Reason])),
                     unicode:characters_to_binary(io_lib:format("~p", [Stacktrace]))}}
    end.

%% The telemetry label of an app message: its constructor name. A Gleam
%% constructor without fields is an atom and one with fields is a tuple
%% headed by an atom, so the label set is the app's finite set of
%% constructors. Any other value (a String or Int message type) is
%% "unknown", so a label never carries message data.
event_label(Msg) when is_atom(Msg) ->
    atom_to_binary(Msg, utf8);
event_label(Msg) when is_tuple(Msg), tuple_size(Msg) > 0, is_atom(element(1, Msg)) ->
    atom_to_binary(element(1, Msg), utf8);
event_label(_) ->
    <<"unknown">>.

%% Store the connections that `brazier/router` navigation effects should
%% navigate in the runtime's process dictionary, before the runtime runs
%% effects. Overwritten on every effect run, so a stale target never leaks.
store_navigation_targets(Subjects) when is_list(Subjects) ->
    erlang:put(brazier_navigation_targets, Subjects),
    nil.

%% The stored navigation targets; [] in a process that never stored any
%% (an effect run outside the runtime, or a spawned effect process).
get_navigation_targets() ->
    case erlang:get(brazier_navigation_targets) of
        undefined -> [];
        Subjects when is_list(Subjects) -> Subjects
    end.


%% The generated brazier_codec:encode_model/1, or {error, nil} when the codec
%% has not been generated.
try_load_codec_encoder() ->
    try_load(encode_model, 1).

%% The generated brazier_codec:decode_model/1.
try_load_codec_decoder() ->
    try_load(decode_model, 1).

%% The generated brazier_codec:decode_event/4.
try_load_codec_event_decoder() ->
    try_load(decode_event, 4).

%% The generated brazier_codec:stream_names/0.
try_load_codec_stream_names() ->
    try_load(stream_names, 0).

try_load(Name, Arity) ->
    case code:ensure_loaded(brazier_codec) of
        {module, brazier_codec} ->
            case erlang:function_exported(brazier_codec, Name, Arity) of
                true -> {ok, erlang:make_fun(brazier_codec, Name, Arity)};
                false -> {error, nil}
            end;
        _ ->
            {error, nil}
    end.

%% {ok, Len} for a live process, {error, nil} for one that has exited: a
%% dead process has no mailbox, so there is no length to report and the
%% caller must handle it as gone, never as slow.
%%
%% The pid must be local. A connection's subject is owned by its transport
%% handler, which runs on the runtime's node (the handler starts the runtime
%% or sends it ClientConnected); process_info raises badarg on a remote pid,
%% which crashes the runtime loudly if that invariant is ever broken.
message_queue_len(Pid) ->
    case erlang:process_info(Pid, message_queue_len) of
        {message_queue_len, Len} -> {ok, Len};
        undefined -> {error, nil}
    end.

%% Exact Erlang term identity (=:=). Pointer-equal terms short-circuit in O(1).
terms_equal(A, B) ->
    A =:= B.

%% Coerce any Gleam value to Dynamic for cached model identity tracking.
to_dynamic(Value) ->
    Value.

%% Enable and clear the per-runtime sync encoder cache in the calling process's
%% dictionary. Only runtime actors enable this so SSR HTTP handlers never retain
%% synced models across requests.
enable_sync_encoder_cache() ->
    erlang:put(brazier_sync_encoder_enabled, true),
    nil.

clear_sync_encoder_cache() ->
    erlang:erase(brazier_sync_encoder_cache),
    nil.

%% Wrap Sync and Encode so that inside a runtime actor, when Sync(State) is
%% identical (=:=) to the previously encoded synced model, the exact same JSON
%% binary is returned without running Encode.
memoize_sync_encoder(Sync, Encode) ->
    fun(State) ->
        Synced = Sync(State),
        case erlang:get(brazier_sync_encoder_enabled) of
            true ->
                case erlang:get(brazier_sync_encoder_cache) of
                    {LastSynced, LastJson} when Synced =:= LastSynced ->
                        LastJson;
                    _ ->
                        Json = Encode(Synced),
                        erlang:put(brazier_sync_encoder_cache, {Synced, Json}),
                        Json
                end;
            _ ->
                Encode(Synced)
        end
    end.

%% Drain up to Limit consecutive EffectDispatched / EffectDispatchedKeyed
%% messages currently at the head of the runtime actor's mailbox, in FIFO order.
%% Never skips or reorders past any other message (client events, joins,
%% disconnects, shutdown, exits, monitors, timers).
drain_queued_effects(Subject, Limit) when is_integer(Limit), Limit > 0 ->
    case erlang:process_info(self(), message_queue_len) of
        {message_queue_len, 0} ->
            [];
        {message_queue_len, _} ->
            case Subject of
                {subject, _Pid, Tag} ->
                    {messages, Msgs} = erlang:process_info(self(), messages),
                    Count = count_leading_effects(Msgs, Tag, 0, Limit),
                    take_leading_effects(Count, Tag, []);
                _ ->
                    []
            end
    end;
drain_queued_effects(_Subject, _Limit) ->
    [].

count_leading_effects(_Msgs, _Tag, Count, Limit) when Count >= Limit ->
    Count;
count_leading_effects([{Tag, {effect_dispatched, _}} | Rest], Tag, Count, Limit) ->
    count_leading_effects(Rest, Tag, Count + 1, Limit);
count_leading_effects([{Tag, {effect_dispatched_keyed, _, _, _}} | Rest], Tag, Count, Limit) ->
    count_leading_effects(Rest, Tag, Count + 1, Limit);
count_leading_effects(_Msgs, _Tag, Count, _Limit) ->
    Count.

take_leading_effects(0, _Tag, Acc) ->
    lists:reverse(Acc);
take_leading_effects(N, Tag, Acc) ->
    receive
        {Tag, {effect_dispatched, _} = Msg} ->
            take_leading_effects(N - 1, Tag, [Msg | Acc]);
        {Tag, {effect_dispatched_keyed, _, _, _} = Msg} ->
            take_leading_effects(N - 1, Tag, [Msg | Acc])
    after 0 ->
        lists:reverse(Acc)
    end.
