classdef PulseGenerator < TestModes.ActionBaseMode
    % Parent class for all pulse generators
    %{
    ABSTRACT BASE — Parent class for SPGU pulse generation modes.

    ROLE
      Implements the common "fire one SPGU pulse train" lifecycle:
        1. initialize_SPGU(P) — SIM/ODSW/SER per the mode in P.
        2. obj.pattern() — abstract; subclass uploads the pulse pattern.
        3. CN 1 — enable SPGU channel 1.
        4. SPUPD 1 — apply the new SPGU setup.
        5. STGP 1, P.trigger_state — trigger output config.
        6. executeMeasurement('SRP', 'SPST') — start pulse run, wait for
                                                SPST status to clear.
        7. shutdown — polite stop.

    AUTHORING A SUBCLASS
      Subclass MUST implement:
        defaults = default_param_list()  [static]   defaults dictionary.
        pattern(obj)                     [method]   write the SPGU
                                                    pattern via
                                                    obj.B1500.write/
                                                    writeBinary.
      Defaults must include at least:
        mode               'PG' or 'ALWG' (passed to initialize_SPGU)
        loadZ              load resistance (Ω)
        trigger_state      0..3 (see PulseALWGTemplate payload)

    PHYSICAL OUTPUT
      None — the act of running emits the pulse train. No Results are
      saved (ActionBaseMode); only Params history is logged on
      first-call / parameter change.

    EXISTING SUBCLASSES
      PulseTrainSingle    one 2-level SPGU pulse burst.
      PulseTrainSUSD      alternating polarity 3-level pulse train.
      PulseTrainALWG      ALWG template — multi-pattern trapezoid trains.
      PulseTrainMixALWG   ALWG variant — cycle-mix multiple patterns.
      PulseTrainMUMDbase  legacy hand-packed MUMD train (do not extend).
    %}

    methods (Abstract, Static)
        % Abstract method: Children must implement the actual measurement loop
        defaults = default_param_list();
    end

    methods
        function obj = PulseGenerator(varargin)
            % CONSTRUCTOR: Handles Configuration Phase.        
            obj@TestModes.ActionBaseMode(varargin{:});
        end
    end
    
    methods (Access = protected)
        function runExp(obj)
            % RUN Execution loop
            P = obj.getParam();
            
            obj.B1500.initialize_SPGU(P.toStruct());

            %% Set pattern of SPGU
            obj.pattern();

            %% Enable SPGU channel
            obj.B1500.write('CN 1');

            %% Apply the setup of the SPGU channel
            obj.B1500.write('SPUPD 1');
            % SPUPD chnum

            %% Defines the trigger output for the SPGU channel
            obj.B1500.write(sprintf('STGP 1, %g', P.trigger_state));
            % STGP chnum, state
            
            obj.B1500.executeMeasurement('SRP', 'SPST');

            obj.B1500.shutdown();
        end
    end

    methods (Abstract)
    % Abstract method: Children must implement the actual measurement loop
    % Commands that define the pattern of pulses
    pattern(obj);
    end

end