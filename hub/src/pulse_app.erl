%% Starts the hub. All settings come from the environment.
-module(pulse_app).
-behaviour(application).
-export([main/0, start/2, stop/1, settings/0]).

%% Called by bin/pulse-hub.
main() ->
    %% The reports of a failed start would hide the one sentence that explains it.
    #{level := Level} = logger:get_primary_config(),
    logger:set_primary_config(level, none),
    case application:ensure_all_started(pulse) of
        {ok, _} ->
            logger:set_primary_config(level, Level),
            io:format("Open http://localhost:~b. Servers connect to port ~b.~n",
                      [pulse_listener:port(pulse_http), pulse_listener:port(pulse_agents)]),
            %% When the whole family has given up, whoever started the hub should know.
            spawn(fun wait/0);
        {error, Reason} ->
            io:format(standard_error, "~ts~n", [case explain(Reason) of none -> io_lib:format("The hub could not start: ~0p", [Reason]); Text -> Text end]),
            halt(2)
    end.

wait() ->
    Ref = erlang:monitor(process, pulse_sup),
    receive {'DOWN', Ref, _, _, _} -> halt(1) end.

%% The sentence is somewhere inside of what OTP wraps around it.
explain({setting, Text}) -> Text;
explain(T) when is_tuple(T) -> explain(tuple_to_list(T));
explain([H | T]) -> case explain(H) of none -> explain(T); Text -> Text end;
explain(_) -> none.

start(_Type, _Args) ->
    case settings() of
        {ok, Settings} -> pulse_sup:start_link(Settings);
        {error, Text} -> {error, {setting, Text}}
    end.

stop(_State) ->
    ok.

settings() ->
    try
        Token = token(),
        {ok, #{token => crypto:hash(sha256, Token),
               agent => {address("PULSE_AGENT_BIND"), port("PULSE_AGENT_PORT", 4871)},
               http => {address("PULSE_HTTP_BIND"), port("PULSE_HTTP_PORT", 4870)},
               record => os:getenv("PULSE_RECORD", ""),
               root => os:getenv("PULSE_WEB", filename:join([code:lib_dir(pulse), "priv", "web"]))}}
    catch
        throw:Text -> {error, Text}
    end.

token() ->
    Text = case os:getenv("PULSE_TOKEN_FILE") of
               false -> os:getenv("PULSE_TOKEN", "");
               File ->
                   case file:read_file(File) of
                       {ok, Bin} -> string:trim(binary_to_list(Bin));
                       {error, _} -> throw(["Could not read the token from ", File, "."])
                   end
           end,
    os:unsetenv("PULSE_TOKEN"),
    Token = unicode:characters_to_binary(Text),
    byte_size(Token) >= 16 orelse
        throw("Set PULSE_TOKEN or PULSE_TOKEN_FILE. The token needs at least 16 characters, for example from: openssl rand -hex 24"),
    Token.

port(Name, Default) ->
    case string:to_integer(os:getenv(Name, integer_to_list(Default))) of
        {N, ""} when N >= 0, N =< 65535 -> N;
        _ -> throw([Name, " has to be a port number."])
    end.

address(Name) ->
    case inet:parse_strict_address(os:getenv(Name, "127.0.0.1")) of
        {ok, Address} -> Address;
        {error, _} -> throw([Name, " has to be an IP address."])
    end.
