function cleanup = measurementCheckpoint(reserveSeconds, budgetSeconds)
% Check for an operator stop or a steady-state time budget.
%{
% Call with no arguments to check for cancellation or an expired budget.
% Call with reserveSeconds to require that much time before starting a pulse.
% Call with (0,budgetSeconds) and retain the returned cleanup to scope one
% budget around all attempts. Blocking instrument calls retain their existing
% timeouts. LAB_MEASUREMENT_STOP_FILE is set only by the shared worker.
%}
if nargin == 2
    previous = budgetState();
    cleanup = onCleanup(@()budgetState(previous));
    budgetState(struct('started',tic,'seconds',budgetSeconds));
end
if nargin == 0
    reserveSeconds = 0;
end
stopFile = getenv('LAB_MEASUREMENT_STOP_FILE');
if ~isempty(stopFile) && isfile(stopFile)
    error('LabMeasurement:Cancelled','Operator requested a stop.');
end
budget = budgetState();
if ~isempty(budget) && toc(budget.started)+reserveSeconds >= budget.seconds
    error('FindSteadyState:TimeBudget', ...
        'Steady-state budget of %.0f s cannot fit the next operation (%.1f s elapsed).', ...
        budget.seconds,toc(budget.started));
end
end

function current = budgetState(varargin)
persistent active
if nargin > 0
    active = varargin{1};
end
current = active;
end
