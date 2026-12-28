%% Talks to one server. Nothing it sends is trusted: every line is limited in
%% size, and only known fields with the right types are passed on.
-module(pulse_agent).
-export([start_link/1, init/1, clean/1]).

-define(MAX_LINE, 1024).

start_link(Token) ->
    {ok, proc_lib:spawn_link(?MODULE, init, [Token])}.

init(Token) ->
    receive
        {socket, Socket} ->
            ok = inet:setopts(Socket, [{packet, line}, {packet_size, ?MAX_LINE}, {recbuf, 262144}, {buffer, 65536}, {keepalive, true}]),
            hello(Socket, Token)
    after 5000 -> ok
    end.

hello(Socket, Token) ->
    case gen_tcp:recv(Socket, 0, 5000) of
        {ok, Line} ->
            case decode(Line) of
                #{<<"t">> := <<"hello">>, <<"token">> := Given, <<"name">> := Name} when is_binary(Given), is_binary(Name) ->
                    %% Comparing hashes in constant time does not tell how much of a guess was right.
                    case crypto:hash_equals(Token, crypto:hash(sha256, Given)) of
                        true ->
                            Server = pulse_state:join(self(), text(Name, 60)),
                            loop(Socket, Server);
                        false ->
                            logger:warning("A server was turned away because its token is wrong"),
                            gen_tcp:close(Socket)
                    end;
                _ -> gen_tcp:close(Socket)
            end;
        {error, _} -> ok
    end.

loop(Socket, Server) ->
    %% The agent reports its load every second. Silence means that it is gone.
    case gen_tcp:recv(Socket, 0, 15000) of
        {ok, Line} ->
            case clean(decode(Line)) of
                ignore -> ok;
                Event -> pulse_state:event(Server, Event)
            end,
            loop(Socket, Server);
        {error, _} ->
            gen_tcp:close(Socket)
    end.

decode(Line) ->
    try json:decode(Line) catch _:_ -> ignore end.

clean(#{<<"t">> := T, <<"id">> := Id, <<"in">> := In, <<"proc">> := P, <<"port">> := Port, <<"peer">> := Peer, <<"kind">> := Kind})
  when T =:= <<"open">>; T =:= <<"fail">> ->
    check([number(Id), is_boolean(In), is_binary(P), port(Port), is_binary(Peer),
           lists:member(Kind, [<<"local">>, <<"private">>, <<"public">>])],
          fun() -> #{t => T, id => Id, in => In, proc => text(P, 16), port => Port, peer => text(Peer, 45), kind => Kind} end);
clean(#{<<"t">> := <<"close">>, <<"id">> := Id, <<"in">> := In, <<"proc">> := P, <<"port">> := Port, <<"received">> := R,
        <<"sent">> := S, <<"ms">> := Ms, <<"rtt">> := Rtt, <<"again">> := Again}) ->
    check([number(Id), is_boolean(In), is_binary(P), port(Port) | [number(N) || N <- [R, S, Ms, Rtt, Again]]],
          fun() -> #{t => <<"close">>, id => Id, in => In, proc => text(P, 16), port => Port, received => R, sent => S,
                     ms => Ms, rtt => Rtt, again => Again} end);
clean(#{<<"t">> := <<"again">>, <<"id">> := Id, <<"proc">> := P, <<"port">> := Port}) ->
    check([number(Id), is_binary(P), port(Port)], fun() -> #{t => <<"again">>, id => Id, proc => text(P, 16), port => Port} end);
clean(#{<<"t">> := T, <<"proc">> := P}) when T =:= <<"exec">>; T =:= <<"oom">> ->
    check([is_binary(P)], fun() -> #{t => T, proc => text(P, 16)} end);
clean(#{<<"t">> := <<"stat">>, <<"cpu">> := Cpu, <<"mem">> := Mem, <<"load">> := Load, <<"lost">> := Lost}) ->
    check([number(N) || N <- [Cpu, Mem, Load, Lost]],
          fun() -> #{t => <<"stat">>, cpu => min(Cpu, 100), mem => min(Mem, 100), load => Load, lost => Lost} end);
clean(_) ->
    ignore.

check(Tests, Make) ->
    case lists:all(fun(X) -> X end, Tests) of true -> Make(); false -> ignore end.

number(N) -> is_number(N) andalso N >= 0 andalso N < 9007199254740992.
port(N) -> is_integer(N) andalso N >= 0 andalso N =< 65535.

%% Visible ASCII only, so that nothing strange reaches a page or a terminal.
text(Bin, Max) ->
    << <<(case C >= 32 andalso C < 127 of true -> C; false -> $? end)>> || <<C>> <= binary:part(Bin, 0, min(Max, byte_size(Bin))) >>.
