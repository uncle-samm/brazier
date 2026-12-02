-module(brazier_log_context_test_ffi).
%% Capture the log context (brazier_ctx metadata) of each line logged while
%% a function runs, with the line's text. As brazier_log_capture_ffi, the
%% primary level is raised for the call and restored after it.
-export([capture/1, log/2]).

capture(Fun) ->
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

log(#{msg := Msg, meta := Meta}, #{config := #{pid := Pid, id := Id}}) ->
    Ctx = maps:get(brazier_ctx, Meta, []),
    Pid ! {brazier_ctx_captured, Id, {text(Msg), Ctx}},
    ok.

collect(Id, Acc) ->
    receive
        {brazier_ctx_captured, Id, Entry} -> collect(Id, [Entry | Acc])
    after 0 ->
        lists:reverse(Acc)
    end.

text({string, String}) -> unicode:characters_to_binary(String);
text(Other) -> unicode:characters_to_binary(io_lib:format("~p", [Other])).
