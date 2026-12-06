classdef ActionBaseMode < TestModes.BaseMode
    % ACTIONBASEMODE Abstract parent class for high-frequency/action-only tasks (pulsing, reading).
    %{
    ============================================================================
    DEVELOPER GUIDE — When to inherit ActionBaseMode instead of BaseMode
    ============================================================================

    PURPOSE
      ActionBaseMode is the cheap-and-fast variant of BaseMode for "atomic
      actions" you call in tight loops: a single SPGU pulse burst, a
      single sampling read, a DC force operation. It is NOT for full
      experiments — those should subclass BaseMode directly.

    WHAT IT CHANGES (relative to BaseMode)
      run() override:
        - Allocates a throwaway Utils.ConfigManager for obj.Results
          (NOT linked to Logger.Results). It is GC'd as soon as the
          enclosing call returns.
          => Logger.Results never grows when you call this mode 10^6 times.
        - Calls runExp() unchanged.
        - On the FIRST run only (HasRunOnce flag), and only if Logger
          exists, calls pushParamSnapshot() so the mode's parameters
          appear at least once in Logger.Params.
      update_parameter(name=val) override:
        - Forwards to BaseMode (P.set inside the param tree).
        - THEN calls pushParamSnapshot() — every parameter change leaves
          a new entry in Logger.Params history. This is the only way to
          reconstruct what an action mode was doing at each point in time.
      Constructor sets NoFig = true (no live plot — actions don't draw).

    WHEN TO USE THIS BASE
      - Your runExp body is a single short hardware operation (pulse,
        read, force) that will be invoked many times by an outer mode.
      - You do NOT need per-call results in Logger.Results; the outer
        mode aggregates whatever measurements matter.
      - You need parameter history (so an analyst can later see which
        pulse voltage was applied at each step).

    HOW TO AUTHOR ONE
      Same SOP as BaseMode (see its payload), but:
        - Do not write into obj.Results expecting it to persist; treat
          it as a return-value channel for callers via obj.someField, or
          poke into the OUTER mode's Results via the parent reference.
        - update_parameter is your friend: callers will use it heavily,
          so make sure your runExp re-reads parameters at the top
          ([P,G] = obj.getParam()) every call.
        - Override anything else only if absolutely necessary; the whole
          point of this class is to be lightweight.

    EXISTING SUBCLASSES
      ForceDC          DC force on multi-channel SMU
      ReadOnce         single SMU sampling measurement
      ReadChannels     multi-channel SMU sampling
      PulseOnce        single SPGU pulse burst
      PulseGenerator   abstract parent for ALWG-style pulse modes
    %}

    properties (Access = private)
        % Flag to track if the initial parameter state has been saved
        HasRunOnce = false;
    end
    
    methods
        function obj = ActionBaseMode(varargin)
            % Pass all arguments up to the standard BaseMode constructor            
            obj@TestModes.BaseMode(varargin{:});
            obj.NoFig = true;
        end
        
        function run(obj)
            Utils.measurementCheckpoint();
            % OVERRIDE RUN: Intercept data logging for high-freq actions.

            % 1. Provide a temporary dummy Results object so runExp() doesn't crash
            % This dummy object is NOT linked to the Logger, so it gets destroyed 
            % automatically after the function ends.
            obj.Results = Utils.ConfigManager();
            
            % 2. Execute the actual action
            obj.runExp();

            % 3. If Logger exists, ensure parameters are logged at least once
            if ~isempty(obj.Logger) && ~obj.HasRunOnce
                obj.pushParamSnapshot();
                obj.HasRunOnce = true;
            end
        end
        
        function update_parameter(obj, varargin)
            % OVERRIDE UPDATE_PARAMETER: Only push to Logger history if values CHANGE.
            
            update_parameter@TestModes.BaseMode(obj, varargin{:});
            
            % Push a new snapshot to the Logger's history tree
            if ~isempty(obj.Logger)
                obj.pushParamSnapshot();
                obj.HasRunOnce = true;
            end
        end
    end
end