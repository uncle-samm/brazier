-module(brazier_log_context_test_ffi).
%% Capture the log context (brazier_ctx metadata) of each line logged while
%% a function runs, with the line's text. As brazier_log_capture_ffi, the
%% primary level is raised for the call and restored after it.
-export([capture/1, capture_modules/1, default_handler_passes/1, log/2]).

capture(Fun) ->
    {Result, Entries} = capture_all(Fun),
    {Result, [{Text, Ctx} || {Text, Ctx, _Module} <- Entries]}.

%% Each line's text with the module it names in its metadata
%% (brazier_context), or <<>> when it names none.
capture_modules(Fun) ->
    {Result, Entries} = capture_all(Fun),
    {Result, [{Text, Module} || {Text, _Ctx, Module} <- Entries]}.

%% Whether OTP's default handler, as a fresh node configures it, would log
%% every line logged while Fun runs. The handler's filters run in order: the
%% first that answers log or stop decides, ignore passes to the next, and
%% filter_default decides when none does (logger_backend). A line in a
%% domain the handler does not log never reaches the terminal or journal.
default_handler_passes(Fun) ->
    Id = list_to_atom("brazier_default_filters_" ++ integer_to_list(erlang:unique_integer([positive]))),
    #{level := PreviousLevel} = logger:get_primary_config(),
    ok = logger:add_handler(Id, ?MODULE, #{level => all, config => #{pid => self(), id => Id, events => true}}),
    ok = logger:set_primary_config(level, all),
    try
        Fun()
    after
        ok = logger:set_primary_config(level, PreviousLevel),
        ok = logger:remove_handler(Id)
    end,
    Events = collect(Id, []),
    true = Events =/= [],
    lists:all(fun default_handler_logs/1, Events).

default_handler_logs(Event) ->
    Filters = [{domain, {fun logger_filters:domain/2, {log, super, [otp, sasl]}}},
               {no_domain, {fun logger_filters:domain/2, {log, undefined, []}}}],
    decide(Filters, Event).

decide([], _Event) -> false;
decide([{_Id, {Filter, Args}} | Rest], Event) ->
    case Filter(Event, Args) of
        stop -> false;
        ignore -> decide(Rest, Event);
        _Logged -> true
    end.

capture_all(Fun) ->
    Id = list_to_atom("brazier_ctx_capture_" ++ integer_to_list(erlang:unique_integer([positive]))),
    #{level := PreviousLevel} = logger:get_primary_config(),
    ok = logger:add_handler(Id, ?MODULE, #{level => all, config => #{pid => self(), id => Id}}),
    ok = logger:set_primary_config(level, all),
    Result = try
        Fun()
    after
        ok = logger:set_primary_config(level, PreviousLevel),
        ok = logger:remove_handler(Id)
    end,
    {Result, collect(Id, [])}.

log(Event, #{config := #{pid := Pid, id := Id, events := true}}) ->
    Pid ! {brazier_ctx_captured, Id, Event},
    ok;
log(#{msg := Msg, meta := Meta}, #{config := #{pid := Pid, id := Id}}) ->
    Ctx = maps:get(brazier_ctx, Meta, []),
    Module = maps:get(brazier_context, Meta, <<>>),
    Pid ! {brazier_ctx_captured, Id, {text(Msg), Ctx, Module}},
    ok.

collect(Id, Acc) ->
    receive
        {brazier_ctx_captured, Id, Entry} -> collect(Id, [Entry | Acc])
    after 0 ->
        lists:reverse(Acc)
    end.

text({string, String}) -> unicode:characters_to_binary(String);
text(Other) -> unicode:characters_to_binary(io_lib:format("~p", [Other])).
