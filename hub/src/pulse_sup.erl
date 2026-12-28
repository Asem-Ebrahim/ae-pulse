%% The family tree. A part that crashes is started again, and the others go on.
%%
%%   pulse_sup
%%     pulse_state        what is happening right now
%%     pulse_agent_sup    one process for each connected server
%%     pulse_viewer_sup   one process for each open page
%%     pulse_agents       waits for servers
%%     pulse_http         waits for browsers
-module(pulse_sup).
-behaviour(supervisor).
-export([start_link/1, init/1]).

start_link(Settings) ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, Settings).

init(#{agent := Agent, http := Http, token := Token, root := Root, record := Record}) ->
    %% The tables belong to this process, so they outlive a crash of pulse_state.
    pulse_state:tables(),
    Family = #{strategy => one_for_one, intensity => 10, period => 10},
    {ok, {Family,
          [#{id => pulse_state, start => {pulse_state, start_link, [Record]}},
           #{id => pulse_agent_sup, type => supervisor, start => {pulse_workers, start_link, [pulse_agent_sup, pulse_agent]}},
           #{id => pulse_viewer_sup, type => supervisor, start => {pulse_workers, start_link, [pulse_viewer_sup, pulse_viewer]}},
           #{id => pulse_agents, start => {pulse_listener, start_link, [pulse_agents, Agent, pulse_agent_sup, 20, Token]}},
           #{id => pulse_http, start => {pulse_listener, start_link, [pulse_http, Http, pulse_viewer_sup, 200, Root]}}]}}.
