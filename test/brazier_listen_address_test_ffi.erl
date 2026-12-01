-module(brazier_listen_address_test_ffi).
-export([connects/2]).

%% Whether a TCP connection to Address:Port opens within a second. The
%% socket is closed again at once.
connects(Address, Port) ->
    {ok, Ip} = inet:parse_strict_address(binary_to_list(Address)),
    case gen_tcp:connect(Ip, Port, [binary, {active, false}], 1000) of
        {ok, Socket} ->
            ok = gen_tcp:close(Socket),
            true;
        {error, _Reason} ->
            false
    end.
