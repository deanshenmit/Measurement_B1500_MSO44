classdef ForceDC < TestModes.ActionBaseMode
    % Perform a multiple-channel B1500 forcing condition
    %{
    PHYSICAL EXPERIMENT
      Apply DC voltage or current setpoints to a list of B1500 channels
      simultaneously. SMU channels (3..10) are driven with DV/DI; SPGU
      channels (1, 102) are driven with the SPGU's DC mode (SPM 0). No
      measurement is performed — this is an action used by other modes
      to impose a bias condition before / between pulses or sweeps.

    INPUTS (.self)
      ADCIntMode/ADCFactor    SMU integration setup (only used if
                              skip_init_shutdown=false)
      skip_init_shutdown true Skip initialize_SMU/initialize_SPGU and
                              smooth_zero/shutdown — used when an outer
                              mode owns the lifecycle.
      IComp/VComp/IRange/VRange
                              Per-type compliance/range values; copied
                              into per-channel Comps/Ranges arrays.
      Channels  [1,6,7,8]     B1500 channel numbers (1=SPGU; 3..10=SMU).
      Types     'VVVV'        Force type per channel ('V' or 'I'); same
                              length as Channels.
      Values    [0,0,0,0]     Force values (V or A) per channel.

    OUTPUT TREE
      None (ActionBaseMode — Results discarded; only param history is
      logged into Logger.Params on first call / parameter change).

    PLOTS
      None (NoFig=true is set by ActionBaseMode).

    GOTCHAS
      - Channel 1 / 102 are SPGU lines; ForceDC switches the SPGU into
        DC mode (SPM 0) and updates SPV; if the gate value isn't
        changing it skips the rewrite to save time.
      - When skip_init_shutdown=false, the destructor smooth_zero ramps
        only SMU channels (3..10), not SPGU. Keep that in mind for
        emergency-stop scenarios.
    %}

    properties
        V_curr = NaN
    end

    methods (Static)
        function defaults = default_param_list()
            defaults = struct();
            defaults.self = struct( ...
                ADCIntMode  = 2, ...     % 0 - Auto, 1 - Manual, 2 - PLC
                ADCFactor   = 3, ...     % integration time coefficient (PLC N)
                skip_init_shutdown = true, ...
                IComp       = 100e-3, ...  % A, current compliance
                VComp       = 5, ...     % V, voltage compliance
                IRange      = 0, ...     % current range (0 = auto)
                VRange      = 50, ...    % voltage range code
                Channels    = [1,6,7,8], ...   % forcing channels
                Types       = 'VVVV',    ...   % forcing types
                Values      = [0,0,0,0] ...   % forcing values
            );
        end
    end
    
    methods
        function obj = ForceDC(varargin)
            % CONSTRUCTOR: Handles Configuration Phase.
            % The logic runs once when the object is created.
            obj@TestModes.ActionBaseMode(varargin{:});

            % Calculate some parameters
            P = obj.getParam();

            if P.isDefined('Channels') && any(ismember([1,102], P.Channels))
                P.set(mode = 'PG');
                P.softAdd( ...
                    loadZ = 1e6, ...
                    Ranges = zeros(1, numel(P.Channels)), ...
                    Comps = zeros(1, numel(P.Channels)) ...
                );
            end

            for i = 1: numel(P.Channels)
                if P.Types(i) == 'V'
                    P.Ranges(i) = P.VRange;
                    P.Comps(i) = P.IComp;
                else
                    P.Ranges(i) = P.IRange;
                    P.Comps(i) = P.VComp;
                end
            end
            obj.V_curr = NaN(size(P.Values));
        end
    end
    
    methods (Access = protected)
        function runExp(obj)
            % RUN Execution loop
            P = obj.getParam();
            isGateOn = P.isDefined('Channels') && any(ismember([1,102], P.Channels));

            % Initialize ADC type, integration time, measurement ranges, and filter
            % Handles: AAD, CMM, CN, RI, FL, AIT, AZ
            % Maybe you want to initialize ahead in other testModes
            if ~P.skip_init_shutdown
                % Initialize SMU
                obj.B1500.initialize_SMU(P.Channels, P.toStruct());
            end


            for idx = 1:numel(P.Channels)
                if P.Channels(idx) > 1 && P.Channels(idx) < 100
                    obj.B1500.write(sprintf('D%s %g,%g,%g,%g', P.Types(idx), P.Channels(idx), ...
                        P.Ranges(idx), P.Values(idx), P.Comps(idx)));
                end
            end

            % Optional: apply DC gate voltage via SPGU
            if isGateOn
                
                if ~P.skip_init_shutdown
                    % Initialize SPGU
                    % Handles: SIM 0, ODSW 1,0,0, SER 1,loadZ
                    obj.B1500.initialize_SPGU(P.toStruct());
                    
                end

                for idx = 1:numel(P.Channels)
                    if P.Channels(idx) == 1 || P.Channels(idx) == 102
                        if  P.Values(idx) ~= obj.V_curr(idx)
                            obj.V_curr(idx) = P.Values(idx);
                            obj.B1500.write('SPRM 0');              % Free run
                            obj.B1500.write(sprintf('SPM %g,0', P.Channels(idx)));             % DC voltage output mode
                            obj.B1500.write(sprintf('SPV %g,0,%g', P.Channels(idx), P.Values(idx)));
                            obj.B1500.write(sprintf('CN %g', P.Channels(idx)));
                            obj.B1500.write(sprintf('SPUPD %g', P.Channels(idx)));
                        end
                        % SPV chnum, src, base: src=0, base=Vg_read for DC mode
                    end
                end
                
            end

            % Disable channels
            if ~P.skip_init_shutdown
                obj.B1500.smooth_zero(10, P.Channels(P.Channels > 1 & P.Channels < 100));
                obj.B1500.shutdown(true);
            end

        end
    end
    
end
