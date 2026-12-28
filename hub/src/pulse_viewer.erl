%% Answers one browser: the page and its files, /state, /health, or the live stream.
-module(pulse_viewer).
-export([start_link/1, init/1]).

-define(MAX_WAITING, 100).

start_link(Root) ->
    {ok, proc_lib:spawn_link(?MODULE, init, [Root])}.

init(Root) ->
    receive
        {socket, Socket} ->
            ok = inet:setopts(Socket, [{packet, http_bin}, {packet_size, 8192}]),
            request(Socket, Root),
            gen_tcp:close(Socket)
    after 5000 -> ok
    end.

request(Socket, Root) ->
    Until = erlang:monotonic_time(millisecond) + 5000,
    case gen_tcp:recv(Socket, 0, 5000) of
        {ok, {http_request, Method, {abs_path, Target}, _}} ->
            case headers(Socket, Until, #{}, 0) of
                {ok, Headers} -> route(Socket, Root, Method, path(Target), Headers);
                error -> ok
            end;
        {ok, _} -> answer(Socket, 400, <<"text/plain">>, <<"Bad request\n">>);
        {error, _} -> ok
    end.

headers(_, _, _, 100) -> error;
headers(Socket, Until, Headers, N) ->
    case gen_tcp:recv(Socket, 0, max(0, Until - erlang:monotonic_time(millisecond))) of
        {ok, {http_header, _, Name, _, Value}} -> headers(Socket, Until, Headers#{Name => Value}, N + 1);
        {ok, http_eoh} -> {ok, Headers};
        _ -> error
    end.

path(Target) -> hd(binary:split(Target, <<"?">>)).

route(Socket, Root, 'GET', Path, Headers) ->
    %% A foreign page could point its own name at this address. Only plain names of this machine pass.
    case host(maps:get('Host', Headers, <<>>)) of
        false -> answer(Socket, 421, <<"text/plain">>, <<"Unknown host. Add it to PULSE_HOSTS.\n">>);
        true -> get(Socket, Root, Path)
    end;
route(Socket, _, _, _, _) ->
    answer(Socket, 405, <<"text/plain">>, <<"Only GET works here\n">>).

host(Host) ->
    Name = re:replace(Host, <<":[0-9]+$">>, <<>>, [{return, list}]),
    Allowed = ["localhost", "127.0.0.1", "[::1]" | string:lexemes(os:getenv("PULSE_HOSTS", ""), ", ")],
    lists:member(string:lowercase(Name), Allowed).

get(Socket, _, <<"/health">>) ->
    %% Asks the process that knows everything, so a stuck hub is not healthy.
    try gen_server:call(pulse_agents, port, 1000), ets:info(pulse_open, size), is_pid(whereis(pulse_state)) of
        true -> answer(Socket, 200, <<"text/plain">>, <<"ok\n">>);
        false -> answer(Socket, 503, <<"text/plain">>, <<"starting\n">>)
    catch _:_ -> answer(Socket, 503, <<"text/plain">>, <<"starting\n">>)
    end;
get(Socket, _, <<"/state">>) ->
    answer(Socket, 200, <<"application/json">>, json:encode(pulse_state:snapshot()));
get(Socket, _, <<"/events">>) ->
    Snapshot = pulse_state:watch(),
    Watched = erlang:monitor(process, pulse_state),
    gen_tcp:send(Socket, [<<"HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-store\r\n"
                            "X-Accel-Buffering: no\r\nConnection: close\r\n\r\nretry: 1000\nevent: state\ndata: ">>,
                          json:encode(Snapshot), <<"\n\n">>]),
    ok = inet:setopts(Socket, [{packet, raw}, {active, once}]),
    stream(Socket, Watched);
get(Socket, Root, Path) ->
    Name = case Path of <<"/">> -> <<"index.html">>; <<"/", Rest/binary>> -> Rest; _ -> <<>> end,
    %% Only plain names, so no path can lead out of the folder.
    case re:run(Name, <<"^[a-z0-9][a-z0-9-]*\\.[a-z0-9]+$">>) of
        {match, _} ->
            case file:read_file(filename:join(Root, Name)) of
                {ok, Bin} -> answer(Socket, 200, type(filename:extension(Name)), Bin);
                {error, _} -> missing(Socket)
            end;
        nomatch -> missing(Socket)
    end.

missing(Socket) -> answer(Socket, 404, <<"text/plain">>, <<"Not found\n">>).

stream(Socket, Watched) ->
    receive
        {batch, Text} ->
            {message_queue_len, Waiting} = process_info(self(), message_queue_len),
            %% A page that cannot keep up is let go. It connects again and starts with the current state.
            case Waiting < ?MAX_WAITING andalso gen_tcp:send(Socket, [<<"data: ">>, Text, <<"\n\n">>]) of
                ok -> stream(Socket, Watched);
                _ -> ok
            end;
        {tcp, Socket, _} -> inet:setopts(Socket, [{active, once}]), stream(Socket, Watched);
        {tcp_closed, Socket} -> ok;
        {tcp_error, Socket, _} -> ok;
        {'DOWN', Watched, _, _, _} -> ok
    after 15000 ->
            case gen_tcp:send(Socket, <<": still here\n\n">>) of
                ok -> stream(Socket, Watched);
                _ -> ok
            end
    end.

type(<<".html">>) -> <<"text/html; charset=utf-8">>;
type(<<".js">>) -> <<"text/javascript; charset=utf-8">>;
type(<<".css">>) -> <<"text/css; charset=utf-8">>;
type(<<".svg">>) -> <<"image/svg+xml">>;
type(<<".json">>) -> <<"application/json">>;
type(<<".woff2">>) -> <<"font/woff2">>;
type(_) -> <<"application/octet-stream">>.

answer(Socket, Code, Type, Body) ->
    gen_tcp:send(Socket, [<<"HTTP/1.1 ">>, integer_to_binary(Code), <<" ">>, reason(Code), <<"\r\nContent-Type: ">>, Type,
                          <<"\r\nContent-Length: ">>, integer_to_binary(iolist_size(Body)),
                          <<"\r\nCache-Control: no-cache\r\nX-Content-Type-Options: nosniff\r\nX-Frame-Options: DENY\r\n"
                            "Referrer-Policy: no-referrer\r\nConnection: close\r\n\r\n">>, Body]).

reason(200) -> <<"OK">>;
reason(400) -> <<"Bad Request">>;
reason(404) -> <<"Not Found">>;
reason(405) -> <<"Method Not Allowed">>;
reason(421) -> <<"Misdirected Request">>;
reason(503) -> <<"Service Unavailable">>.
