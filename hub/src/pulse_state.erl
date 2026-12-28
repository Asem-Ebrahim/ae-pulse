%% Knows what is happening right now and tells every open page, ten times a second.
%%
%% The facts live in two ETS tables that belong to the supervisor. If this process
%% crashes, its successor continues with the same facts.
-module(pulse_state).
-behaviour(gen_server).
-export([tables/0, start_link/1, join/2, event/2, watch/0, snapshot/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-define(MAX_OPEN, 5000).     % connections that are remembered for each hub
-define(MAX_BATCH, 1500).    % events in one message to the pages
-define(TICK, 100).

tables() ->
    ets:new(pulse_open, [named_table, public, ordered_set]),
    ets:new(pulse_servers, [named_table, public, set]),
    ok.

start_link(Record) ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, Record, []).

join(Pid, Name) -> gen_server:call(?MODULE, {join, Pid, Name}).
event(Server, Event) -> gen_server:cast(?MODULE, {event, Server, Event}).
%% The answer and all later batches fit together without a gap.
watch() -> gen_server:call(?MODULE, {watch, self()}).

snapshot() ->
    #{servers => [#{id => Id, name => Name, stat => Stat} || {Id, _, Name, Stat} <- ets:tab2list(pulse_servers)],
      open => [Event#{s => Server} || {{Server, _}, Event} <- ets:tab2list(pulse_open)]}.

init(Record) ->
    %% After a crash: the servers are still connected, so watch them again.
    [erlang:monitor(process, Pid) || {_, Pid, _, _} <- ets:tab2list(pulse_servers)],
    timer:send_interval(?TICK, tick),
    File = case Record of
               "" -> none;
               _ -> {ok, F} = file:open(Record, [append, raw, binary]), F
           end,
    {ok, #{batch => [], size => 0, skipped => 0, viewers => #{}, file => File, start => erlang:monotonic_time(millisecond)}}.

handle_call({join, Pid, Name}, _From, S) ->
    Id = erlang:unique_integer([positive, monotonic]),
    erlang:monitor(process, Pid),
    ets:insert(pulse_servers, {Id, Pid, Name, null}),
    {reply, Id, add(#{t => <<"join">>, s => Id, name => Name}, S)};
handle_call({watch, Pid}, _From, S0) ->
    S = #{viewers := Viewers} = send(S0),
    Ref = erlang:monitor(process, Pid),
    {reply, snapshot(), S#{viewers := Viewers#{Pid => Ref}}}.

handle_cast({event, Server, Event}, S) ->
    case ets:member(pulse_servers, Server) of
        true ->
            remember(Server, Event),
            {noreply, add(Event#{s => Server}, S)};
        false ->
            {noreply, S}
    end.

handle_info(tick, S) ->
    {noreply, send(S)};
handle_info({'DOWN', _, process, Pid, _}, S = #{viewers := Viewers}) ->
    Gone = [Id || {Id, P, _, _} <- ets:tab2list(pulse_servers), P =:= Pid],
    S1 = lists:foldl(fun(Id, Acc) ->
                             ets:delete(pulse_servers, Id),
                             ets:match_delete(pulse_open, {{Id, '_'}, '_'}),
                             add(#{t => <<"leave">>, s => Id}, Acc)
                     end, S, Gone),
    {noreply, S1#{viewers := maps:remove(Pid, Viewers)}};
handle_info(_, S) ->
    {noreply, S}.

remember(Server, Event = #{t := <<"open">>, id := Id}) ->
    case ets:info(pulse_open, size) < ?MAX_OPEN of
        true -> ets:insert(pulse_open, {{Server, Id}, Event});
        false -> ok
    end;
remember(Server, #{t := <<"close">>, id := Id}) ->
    ets:delete(pulse_open, {Server, Id});
remember(Server, Event = #{t := <<"stat">>}) ->
    ets:update_element(pulse_servers, Server, {4, maps:remove(t, Event)});
remember(_, _) ->
    ok.

%% Under very heavy load the pages miss events, but the hub stays alive and says so.
add(Event, S = #{size := Size, batch := Batch}) when Size < ?MAX_BATCH ->
    S#{batch := [Event | Batch], size := Size + 1};
add(_, S = #{skipped := N}) ->
    S#{skipped := N + 1}.

send(S = #{size := 0}) ->
    S;
send(S = #{batch := Batch, skipped := Skipped, viewers := Viewers, file := File, start := Start}) ->
    At = erlang:monotonic_time(millisecond) - Start,
    Text = iolist_to_binary(json:encode(#{at => At, skipped => Skipped, events => lists:reverse(Batch)})),
    [Pid ! {batch, Text} || Pid <- maps:keys(Viewers)],
    File =:= none orelse file:write(File, [Text, $\n]),
    S#{batch := [], size := 0, skipped := 0}.
