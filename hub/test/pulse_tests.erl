-module(pulse_tests).
-include_lib("eunit/include/eunit.hrl").

-define(TOKEN, "a-token-for-tests-only").

start() ->
    logger:set_primary_config(level, none),
    os:putenv("PULSE_TOKEN", ?TOKEN),
    os:putenv("PULSE_AGENT_PORT", "0"),
    os:putenv("PULSE_HTTP_PORT", "0"),
    Root = "build/test/web",
    ok = filelib:ensure_path(Root),
    ok = file:write_file(Root ++ "/index.html", "<!doctype html>page"),
    ok = file:write_file("build/test/secret.txt", "secret"),
    os:putenv("PULSE_WEB", Root),
    {ok, _} = application:ensure_all_started(pulse),
    ok.

stop(_) -> application:stop(pulse).

all_test_() ->
    {foreach, fun start/0, fun stop/1,
     [fun(_) -> {atom_to_list(F), {timeout, 20, fun() -> run(F) end}} end
      || F <- [pages, hosts, strangers, live, garbage, survives_a_crash, server_leaves, many]]}.

run(pages) ->
    ?assertMatch({200, <<"<!doctype html>page">>}, fetch("/")),
    ?assertMatch({200, <<"ok\n">>}, fetch("/health")),
    [?assertMatch({404, _}, fetch(P)) || P <- ["/../secret.txt", "/%2e%2e/secret.txt", "//etc/passwd", "/nothing.js", "/a/b.js", "/.env"]],
    ?assertMatch({405, _}, http("POST / HTTP/1.1\r\nHost: localhost\r\n\r\n")),
    ?assertMatch({400, _}, http("hello\r\n\r\n")),
    ?assertEqual(closed, http(["GET / HTTP/1.1\r\n", [["X-", integer_to_list(N), ": 1\r\n"] || N <- lists:seq(1, 200)], "\r\n"]));
run(hosts) ->
    %% A foreign page must not read the hub through a name that it controls.
    ?assertMatch({421, _}, http("GET /state HTTP/1.1\r\nHost: evil.example\r\n\r\n")),
    ?assertMatch({421, _}, http("GET /state HTTP/1.1\r\n\r\n")),
    ?assertMatch({200, _}, http("GET /state HTTP/1.1\r\nHost: LOCALHOST:4870\r\n\r\n"));
run(strangers) ->
    A = dial(),
    say(A, #{t => <<"hello">>, token => <<"wrong">>, name => <<"x">>}),
    ?assertEqual({error, closed}, gen_tcp:recv(A, 0, 1000)),
    B = dial(),
    say(B, open(1)),
    ?assertEqual({error, closed}, gen_tcp:recv(B, 0, 1000)),
    ?assertMatch(#{<<"servers">> := [], <<"open">> := []}, state());
run(live) ->
    A = agent(),
    say(A, open(1)),
    wait(fun() -> length(maps:get(<<"open">>, state())) =:= 1 end),
    {V, First} = view(),
    ?assertMatch(#{<<"servers">> := [#{<<"name">> := <<"test">>}], <<"open">> := [#{<<"id">> := 1, <<"proc">> := <<"nginx">>}]}, First),
    say(A, open(2)),
    ?assertMatch([#{<<"t">> := <<"open">>, <<"id">> := 2}], events(V)),
    say(A, close(1)),
    ?assertMatch([#{<<"t">> := <<"close">>, <<"id">> := 1, <<"sent">> := 2000}], events(V)),
    wait(fun() -> length(maps:get(<<"open">>, state())) =:= 1 end);
run(garbage) ->
    A = agent(),
    [gen_tcp:send(A, L) || L <- ["nonsense\n", "{}\n", "[]\n", "null\n", <<255, 254, 10>>, "{\"t\":\"open\"}\n"]],
    say(A, (open(1))#{id := -1}),
    say(A, (open(1))#{port := 70000}),
    say(A, (open(1))#{proc := <<"<b>\n\e[31m-a-very-long-name">>, extra => <<"dropped">>}),
    wait(fun() -> maps:get(<<"open">>, state()) =/= [] end),
    [Only] = maps:get(<<"open">>, state()),
    ?assertEqual(<<"<b>??[31m-a-very">>, maps:get(<<"proc">>, Only)),
    ?assertNot(is_map_key(<<"extra">>, Only)),
    gen_tcp:send(A, binary:copy(<<"x">>, 100000)),
    ?assertMatch({error, _}, gen_tcp:recv(A, 0, 2000)),
    ?assertMatch({200, _}, fetch("/health"));
run(survives_a_crash) ->
    A = agent(),
    say(A, open(1)),
    wait(fun() -> length(maps:get(<<"open">>, state())) =:= 1 end),
    Before = whereis(pulse_state),
    exit(Before, kill),
    wait(fun() -> P = whereis(pulse_state), is_pid(P) andalso P =/= Before end),
    %% The same server is still connected, and nothing was forgotten.
    say(A, open(2)),
    wait(fun() -> length(maps:get(<<"open">>, state())) =:= 2 end),
    gen_tcp:close(A),
    wait(fun() -> maps:get(<<"servers">>, state()) =:= [] end),
    Http = whereis(pulse_http),
    exit(Http, kill),
    wait(fun() -> P = whereis(pulse_http), is_pid(P) andalso P =/= Http end),
    ?assertMatch({200, _}, fetch("/health"));
run(server_leaves) ->
    A = agent(),
    B = agent(),
    say(A, open(1)),
    say(B, open(1)),
    wait(fun() -> length(maps:get(<<"open">>, state())) =:= 2 end),
    {V, _} = view(),
    gen_tcp:close(A),
    ?assertMatch([#{<<"t">> := <<"leave">>}], events(V)),
    ?assertMatch(#{<<"servers">> := [_], <<"open">> := [_]}, state());
run(many) ->
    A = agent(),
    {V, _} = view(),
    ok = gen_tcp:send(A, [[json:encode(open(N)), $\n] || N <- lists:seq(1, 20000)]),
    wait(fun() -> length(maps:get(<<"open">>, state())) =:= 5000 end),
    ?assert(length(events(V)) =< 1500),
    ?assertMatch({200, _}, fetch("/health")).

%% ---- Helpers

open(Id) -> #{t => <<"open">>, id => Id, in => true, proc => <<"nginx">>, port => 443, peer => <<"203.0.x.x">>, kind => <<"public">>}.
close(Id) -> #{t => <<"close">>, id => Id, in => true, proc => <<"nginx">>, port => 443, received => 100, sent => 2000, ms => 12, rtt => 900, again => 0}.

dial() ->
    {ok, S} = gen_tcp:connect("127.0.0.1", pulse_listener:port(pulse_agents), [binary, {active, false}]),
    S.

agent() ->
    S = dial(),
    N = length(maps:get(<<"servers">>, state())),
    say(S, #{t => <<"hello">>, token => <<?TOKEN>>, name => <<"test">>}),
    wait(fun() -> length(maps:get(<<"servers">>, state())) =:= N + 1 end),
    S.

say(S, Map) -> gen_tcp:send(S, [json:encode(Map), $\n]).

state() -> {200, Body} = fetch("/state"), json:decode(Body).
fetch(Path) -> http(["GET ", Path, " HTTP/1.1\r\nHost: localhost\r\n\r\n"]).

http(Text) ->
    {ok, S} = gen_tcp:connect("127.0.0.1", pulse_listener:port(pulse_http), [binary, {active, false}]),
    gen_tcp:send(S, Text),
    case rest(S, <<>>) of
        <<"HTTP/1.1 ", Code:3/binary, Rest/binary>> ->
            [_, Body] = binary:split(Rest, <<"\r\n\r\n">>),
            {binary_to_integer(Code), Body};
        <<>> -> closed
    end.

rest(S, Acc) ->
    case gen_tcp:recv(S, 0, 5000) of {ok, B} -> rest(S, <<Acc/binary, B/binary>>); {error, _} -> Acc end.

view() ->
    {ok, S} = gen_tcp:connect("127.0.0.1", pulse_listener:port(pulse_http), [binary, {active, false}, {packet, line}, {buffer, 1000000}]),
    gen_tcp:send(S, "GET /events HTTP/1.1\r\nHost: localhost\r\n\r\n"),
    {S, data(S)}.

data(S) ->
    case gen_tcp:recv(S, 0, 5000) of
        {ok, <<"data: ", Json/binary>>} -> json:decode(string:trim(Json));
        {ok, _} -> data(S)
    end.

events(V) -> maps:get(<<"events">>, data(V)).

wait(F) -> wait(F, 100).
wait(_, 0) -> error(waited_too_long);
wait(F, N) ->
    case (try F() catch _:_ -> false end) of true -> ok; _ -> timer:sleep(50), wait(F, N - 1) end.
