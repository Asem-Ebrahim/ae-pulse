%% Accepts connections on one port and gives each one its own process.
-module(pulse_listener).
-behaviour(gen_server).
-export([start_link/5, port/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

start_link(Name, Address, Family, Limit, Argument) ->
    gen_server:start_link({local, Name}, ?MODULE, {Name, Address, Family, Limit, Argument}, []).

port(Name) ->
    gen_server:call(Name, port).

init({Name, {Ip, Port}, Family, Limit, Argument}) ->
    Kind = case tuple_size(Ip) of 4 -> inet; 8 -> inet6 end,
    case gen_tcp:listen(Port, [binary, Kind, {ip, Ip}, {active, false}, {reuseaddr, true}, {backlog, 128},
                               {nodelay, true}, {send_timeout, 5000}, {send_timeout_close, true}]) of
        {ok, Socket} ->
            spawn_link(fun() -> accept(Socket, Family, Limit, Argument) end),
            {ok, Socket};
        {error, Reason} ->
            {stop, {setting, io_lib:format("~s could not use port ~b: ~s.", [Name, Port, inet:format_error(Reason)])}}
    end.

handle_call(port, _From, Socket) ->
    {ok, Port} = inet:port(Socket),
    {reply, Port, Socket}.

handle_cast(_, Socket) -> {noreply, Socket}.
handle_info(_, Socket) -> {noreply, Socket}.

accept(Listen, Family, Limit, Argument) ->
    case gen_tcp:accept(Listen) of
        {ok, Socket} ->
            Busy = proplists:get_value(active, supervisor:count_children(Family)),
            case Busy < Limit andalso supervisor:start_child(Family, [Argument]) of
                {ok, Pid} ->
                    case gen_tcp:controlling_process(Socket, Pid) of
                        ok -> Pid ! {socket, Socket};
                        {error, _} -> exit(Pid, kill)
                    end;
                _ ->
                    gen_tcp:close(Socket)
            end;
        {error, closed} ->
            exit(closed);
        {error, _} ->
            %% For example too many open files. Waiting gives others time to close theirs.
            timer:sleep(200)
    end,
    accept(Listen, Family, Limit, Argument).
