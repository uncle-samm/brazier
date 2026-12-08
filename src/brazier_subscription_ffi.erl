-module(brazier_subscription_ffi).
-export([receive_with_commands/3, receive_with_commands/4]).

%% Maximum consecutive identical PubSub notifications collapsed in one batch so
%% a flooded topic cannot starve listener commands or owner-exit handling.
-define(MAX_DEDUP_BURST, 1024).

%% Receive a command from a Gleam Subject, a tagged PubSub notification, or
%% the DOWN message of the owning runtime's monitor.
%%
%% Subject is a Gleam record: {subject, Pid, Tag}
%% Messages sent via process.send(subject, msg) arrive as {Tag, Msg}.
%% PubSub broadcasts arrive as {brazier_pubsub, Topic, Message}.
%% OwnerMonitor is the reference returned by erlang:monitor(process, Runtime).
%%
%% Returns Gleam-compatible tuples matching ListenerReceiveResult variants:
%%   {command_received, Msg}                 — CommandReceived
%%   {notification_received, Topic, Message} — NotificationReceived
%%   {owner_exited, ReasonBinary}            — OwnerExited
%%   receive_timeout                         — ReceiveTimeout
%%
%% When consecutive identical PubSub notifications are already queued at the
%% head of the listener's mailbox, they are collapsed before forwarding without
%% ever reordering past commands, other topics/payloads, or DOWN messages.
receive_with_commands(Subject, OwnerMonitor, Timeout) ->
    receive_with_commands(Subject, OwnerMonitor, Timeout, true).

receive_with_commands(Subject, OwnerMonitor, Timeout, MatchPayload) ->
    case erlang:erase(brazier_listener_peek) of
        undefined ->
            receive_next(Subject, OwnerMonitor, Timeout, MatchPayload);
        {notification_received, Topic, Msg} = Event ->
            drain_same_pubsub(Topic, Msg, Subject, OwnerMonitor, MatchPayload, ?MAX_DEDUP_BURST),
            Event;
        Event ->
            Event
    end.

receive_next(Subject, OwnerMonitor, Timeout, MatchPayload) ->
    {subject, _Pid, Tag} = Subject,
    receive
        {Tag, Msg} ->
            {command_received, Msg};
        {brazier_pubsub, Topic, Msg} ->
            drain_same_pubsub(Topic, Msg, Subject, OwnerMonitor, MatchPayload, ?MAX_DEDUP_BURST),
            {notification_received, Topic, Msg};
        {'DOWN', OwnerMonitor, process, _OwnerPid, Reason} ->
            {owner_exited, unicode:characters_to_binary(io_lib:format("~p", [Reason]))};
        Other ->
            brazier_log_ffi:warning(<<"brazier.subscription">>, "Discarding unexpected listener message: ~p", [Other]),
            receive_next(Subject, OwnerMonitor, Timeout, MatchPayload)
    after
        Timeout ->
            receive_timeout
    end.

drain_same_pubsub(_Topic, _Msg, _Subject, _OwnerMonitor, _MatchPayload, 0) ->
    ok;
drain_same_pubsub(Topic, Msg, Subject, OwnerMonitor, MatchPayload, Remaining) ->
    {subject, _Pid, Tag} = Subject,
    receive
        {brazier_pubsub, Topic, NextMsg} when not MatchPayload; NextMsg =:= Msg ->
            drain_same_pubsub(Topic, Msg, Subject, OwnerMonitor, MatchPayload, Remaining - 1);
        {brazier_pubsub, OtherTopic, OtherMsg} ->
            erlang:put(brazier_listener_peek, {notification_received, OtherTopic, OtherMsg}),
            ok;
        {Tag, Cmd} ->
            erlang:put(brazier_listener_peek, {command_received, Cmd}),
            ok;
        {'DOWN', OwnerMonitor, process, _OwnerPid, Reason} ->
            erlang:put(brazier_listener_peek,
                       {owner_exited, unicode:characters_to_binary(io_lib:format("~p", [Reason]))}),
            ok;
        Other ->
            brazier_log_ffi:warning(<<"brazier.subscription">>, "Discarding unexpected listener message: ~p", [Other]),
            drain_same_pubsub(Topic, Msg, Subject, OwnerMonitor, MatchPayload, Remaining)
    after 0 ->
        ok
    end.
