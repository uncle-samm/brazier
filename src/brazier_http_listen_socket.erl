-module(brazier_http_listen_socket).
%% Owner of one Brazier HTTP listener's listen socket.
%%
%% WHY A PROCESS OF ITS OWN. A port is closed by the runtime when its owner
%% exits, but that close is asynchronous: the owner's exit (and so its
%% supervisor's view of "stopped") can come before the OS releases the
%% address. A listener restarted at once (a rest_for_one restart of the
%% application tree, or a stop followed by a start on the same port) then
%% fails with eaddrinuse. Under load that was 366 of 20000 rebinds in a
%% plain-Erlang reproduction, and 0 of 20000 with an explicit gen_tcp:close
%% before the owner exits. A supervisor has no terminate callback, so it
%% cannot close the socket itself.
%%
%% This gen_server opens the socket in init/1, traps exits, and closes the
%% socket in terminate/2. gen_tcp:close/1 returns once the port is closed,
%% so by the time this process is reported down the address is free again.
%%
%% Reference: ranch_acceptors_sup keeps the listen socket in its process
%% dictionary and never closes it (ranch master, read 2026-11-03), so ranch
%% has the same asynchronous close. Thousand Island gives the socket to a
%% dedicated `ThousandIsland.Listener` GenServer that starts before the
%% acceptor pool under a rest_for_one supervisor; that is the structure used
%% here, with the explicit close in terminate/2 added.
%%
%% The listener tree (brazier_http_listener_sup) is rest_for_one:
%%   conns -> listen socket (this) -> acceptors
%% Children stop in reverse order, so a stopping listener stops the
%% acceptors first, then closes the listen socket, then drains the
%% connections. Restarting this process restarts the acceptors too, so no
%% acceptor ever accepts on a closed socket.
%%
%% The bound port and the socket are published to the connection owner
%% (brazier_http_conns), which every sibling can reach by its registered
%% name. A restart rebinds the port bound first, so a port-0 listener keeps
%% its port.
-behaviour(gen_server).

-export([start_link/4]).
%% The listen address, for brazier/transport/server: `any` or an inet
%% address tuple.
-export([any_address/0, parse_address/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

%% {ok, Pid} | {error, {listen_failed, Port, Posix}} when the port cannot be
%% bound: brazier_http_listener_sup names Posix in the start error.
start_link(ConnsName, Address, Backlog, SendTimeoutMs) ->
    gen_server:start_link(?MODULE, {ConnsName, Address, Backlog, SendTimeoutMs}, []).

any_address() -> any.

%% {ok, Address} | {error, nil}: a dotted IPv4 or an IPv6 address, never a
%% host name, so binding cannot depend on DNS.
parse_address(Text) when is_binary(Text) ->
    case inet:parse_strict_address(binary_to_list(Text)) of
        {ok, Address} -> {ok, Address};
        {error, einval} -> {error, nil}
    end.

init({ConnsName, Address, Backlog, SendTimeoutMs}) ->
    true = brazier_http_conns:is_name(ConnsName),
    %% INVARIANT: brazier/transport/server parsed the address with
    %% parse_address/1, or it is `any`.
    true = Address =:= any orelse is_tuple(Address),
    true = is_integer(Backlog) andalso Backlog > 0,
    true = is_integer(SendTimeoutMs) andalso SendTimeoutMs > 0,
    %% Trap exits so a shutdown from the supervisor runs terminate/2, and so
    %% the socket's own exit (it is linked to its owner) arrives as a message.
    process_flag(trap_exit, true),
    Port = brazier_http_conns:get_port(ConnsName),
    Opts = [
        binary,
        {active, false},
        {packet, raw},
        {reuseaddr, true},
        {backlog, Backlog},
        {nodelay, true},
        {send_timeout, SendTimeoutMs},
        {send_timeout_close, true}
    ] ++ address_options(Address),
    case gen_tcp:listen(Port, Opts) of
        {ok, Socket} ->
            case inet:port(Socket) of
                {ok, BoundPort} ->
                    ok = brazier_http_conns:set_listen_socket(ConnsName, Socket, BoundPort),
                    brazier_log_ffi:info(<<"brazier.http_listen_socket">>, "listening on port ~p (address ~p)",
                                        [BoundPort, Address]),
                    {ok, #{socket => Socket, port => BoundPort}};
                {error, Reason} ->
                    brazier_log_ffi:error(<<"brazier.http_listen_socket">>, "could not read bound port: ~p",
                                         [Reason]),
                    ok = gen_tcp:close(Socket),
                    {stop, {bound_port_unavailable, Reason}}
            end;
        {error, Reason} ->
            brazier_log_ffi:error(<<"brazier.http_listen_socket">>, "failed to listen on port ~p: ~p",
                                 [Port, Reason]),
            {stop, {listen_failed, Port, Reason}}
    end.

%% `any` keeps gen_tcp's default (every IPv4 interface). An IPv6 address
%% needs inet6 as well as the address.
address_options(any) -> [];
address_options(Address) when tuple_size(Address) =:= 4 -> [{ip, Address}];
address_options(Address) when tuple_size(Address) =:= 8 -> [inet6, {ip, Address}].

handle_call(Other, From, State) ->
    brazier_log_ffi:error(<<"brazier.http_listen_socket">>, "unexpected call ~p from ~p", [Other, From]),
    {reply, {error, unexpected_call}, State}.

handle_cast(Other, State) ->
    brazier_log_ffi:error(<<"brazier.http_listen_socket">>, "unexpected cast ~p", [Other]),
    {noreply, State}.

%% The socket closed under us (it is linked to this process). Stop loudly:
%% the supervisor restarts this process and the acceptors behind it.
handle_info({'EXIT', Socket, Reason}, State = #{socket := Socket, port := Port}) ->
    brazier_log_ffi:error(<<"brazier.http_listen_socket">>, "listen socket on port ~p closed: ~p",
                         [Port, Reason]),
    {stop, {listen_socket_closed, Reason}, State#{socket := closed}};
handle_info(Other, State) ->
    brazier_log_ffi:warning(<<"brazier.http_listen_socket">>, "unexpected message ~p", [Other]),
    {noreply, State}.

terminate(Reason, #{socket := closed, port := Port}) ->
    brazier_log_ffi:info(<<"brazier.http_listen_socket">>, "stopped (~p), port ~p was already closed",
                        [Reason, Port]);
terminate(Reason, #{socket := Socket, port := Port}) ->
    %% Synchronous: the port is closed when this returns, so whoever sees
    %% this process exit can bind the port again.
    ok = gen_tcp:close(Socket),
    brazier_log_ffi:info(<<"brazier.http_listen_socket">>, "closed listen socket on port ~p (~p)",
                        [Port, Reason]).
