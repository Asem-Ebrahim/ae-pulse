%% Holds the processes of one kind. A connection that ends is not started again,
%% because the other side has to call back anyway.
-module(pulse_workers).
-behaviour(supervisor).
-export([start_link/2, init/1]).

start_link(Name, Module) ->
    supervisor:start_link({local, Name}, ?MODULE, Module).

init(Module) ->
    {ok, {#{strategy => simple_one_for_one},
          [#{id => Module, start => {Module, start_link, []}, restart => temporary, shutdown => 1000}]}}.
