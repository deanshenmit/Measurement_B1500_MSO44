classdef PulseParamServo < TestModes.BaseMode
    % Finetune one parameter in a repetitive pulse train until stable oscilloscope output
    %{
    PHYSICAL EXPERIMENT
      Closed-loop tuning of a single named parameter (default 'V_back')
      of a sub-PulseGenerator (default PulseTrainDescV). Each iteration:
        1. Apply current Servo value, fire pulse train, capture FastFrame
           waveforms on chIdx.
        2. Reduce the M frames to a y_sequence (mean per frame) and a
           [y_min; y_max] envelope.
        3. Feed y_sequence to Utils.BlackBoxZeroSeeker (MPC mode), which
           returns a new Servo value targeting a zero-mean output.
      Stops when BBZS reports converged (output stable inside the
      vertical_scale band for target_length frames) or after max_steps.
      Auto-rescales VRead if conductance*VRead would drive the offset
      current > 100 µA.

    INPUTS (.self)
      pulseGeneratorMode 'PulseTrainDescV'
      Hardware: ADCIntMode/ADCFactor/IRange/VRange/VComp/VRead   B1500 setup.
      Scope:    chIdx, vertical_scale, horizontal_window/position,
                sample_rate, FastFrame_count, all_frames.
      Servo:    target_length 300       BBZS convergence requirement.
                conductance 2.41e-3     used to set IOffset = -G*VRead.
                error_threshold 5e-3    BBZS y-tolerance (V).
                feedback_gain 1e-4     signed initial d(scope V)/d(parameter).
                                      Negative values select an inverting plant.
                max_steps 20.
                is_resetting false      reset BBZS each call?
                stop_at_bound false     block path returns after an actually
                                        measured bound fails convergence.
                field_name 'V_back'     parameter to tune.
                name_display '$V_{back}$ [V]'   plot legend.
                start_point -2.4 / lower_bound -3 / upper_bound 0.
      .global S/D/Offset_channel/TIA_gain
      .PulseTrainDescV.self            pass-through to sub-mode.

    OUTPUT TREE
      voltageCap         vertical_scale*5 (the BBZS y-limit).
      paramDisplay       label for the parameter axis.
      sequence(idx)      array (one entry per BBZS iteration), each:
        .voltageSequence    [M x 1] mean voltage per frame.
        .voltageBoundary    [M x 2] min/max envelope.
        .parameterServo     Servo value used.
        .predictedSequence  BBZS-predicted next y trajectory.
        .parameterNext      Servo value for next iteration.
      paramTarget        converged Servo value.
      maxLength          BBZS-extrapolated stable run-length (frames).
      Block path: converged / terminationReason distinguish natural convergence,
      max_steps and bound_unconverged; sequence.convergence preserves diagnostics.
      The parent may recondition/update G_ss after bound_unconverged, never
      automatically retrying an acquisition/transfer failure.
      predictedSequence  final BBZS-predicted y trajectory.

    PLOTS
      plotResults: actual end-at-base residual (mV), raw-envelope summary and
      +/-error threshold on the left; independently scaled applied parameter
      history on the right. The measured sequence is separate from forecasts;
      title reports stop reason and extrapolated length when available.

    BLOCK ACQUISITION
      PulseTrainDescVBlock uses nested SampleTransient real-frame acquisition,
      actual timebase/rearm guard and guarded post-back V_base mean voltages.
      It runs the COMPLETE original BBZS loop to its normal stop condition;
      BBZS control laws/trust regions are unchanged; feedback_gain selects the
      plant direction with the original positive default. Raw captures live under
      PulseParamServo/SampleTransient; sequence records link captureRun and timing.
      Only V_back is supported in this branch; legacy acquisition is unchanged.
      RetentionAdaptive copies the complete per-window pulse template to all
      three stages; only V_back is tuned here. SampleTransient may negotiate
      longer end dwell/capture padding at V_rest for actual scope timing.

    SHARED FEEDBACK
      createFeedback(P) returns the same BBZS/MPC controller used internally.
      P supplies start_point/lower_bound/upper_bound/all_frames/error_threshold/
      max_steps/target_length/feedback_gain; errors and limits remain in scope volts.

    GOTCHAS
      - feedback_gain sign must match the measured local plant response.
        BBZS pins this direction; a wrong sign clips observed gradients toward
        zero and can drive the parameter to a bound. Save/inspect direction.
    %}

    properties
        PulseGenerator
        Transient
        BBZS
    end

    methods (Static)
        function defaults = default_param_list()
            defaults = struct();
            defaults.self = struct( ...
                pulseGeneratorMode = 'PulseTrainDescV', ...
                ADCIntMode = 2, ...    % 0 - Auto 1 - Manual 2 - PLC
                ADCFactor = 3, ...     % 3 - 0.05 s for PLC
                IRange = 16, ...       % 16 - Current measurement range 100uA
                VRange = 5, ...        % 5 - Voltage measurement range 500mV
                VComp = 20, ...        % V
                VRead = 0.02, ...      % V, direction need to be chosen so that servo parameter and output align directions
                chIdx = 1, ...         % oscilloscope channel number
                vertical_scale = 10e-3, ... % Volts per division
                horizontal_window = 400e-6, ... % Seconds
                horizontal_position = 92, ... % 0 to 95
                sample_rate = 1e6, ... % MS/s
                FastFrame_count = 300, ...
                target_length = 300, ...
                all_frames = true, ... 
                conductance = 2.41e-3, ... % S
                error_threshold = 5e-3, ... % V
                feedback_gain = 1e-4, ... % signed scope-voltage / tuned-parameter gain
                max_steps = 20, ... 
                is_resetting = false, ... % if resetting BBZS every run
                stop_at_bound = false, ... % block path: return for parent G_ss refresh
                field_name = 'V_back', ...
                name_display = '$V_{back}$ [V]', ...
                start_point = 0, ... 
                lower_bound = -3, ... 
                upper_bound = 0 ...
            );
            defaults.SampleTransient.self=struct(pulseGeneratorMode='PulseTrainDescVBlock');
            defaults.global = struct( ...
                S = 7, ...
                D = 6, ...
                Offset_channel = 8, ...
                TIA_gain = 1e4 ...
            );
            defaults.PulseTrainDescV.self = struct( ...
                trigger_state = 1, ...
                repeat = 300, ...
                loadZ = 1e6, ... % Ohm
                skip_meas = false ...
            );
        end
    end
    
    methods
        function obj = PulseParamServo(b15, scope, overrides, pathArray, logger)
            % CONSTRUCTOR: Handles Configuration Phase.
            % The logic runs once when the object is created.
            obj@TestModes.BaseMode(b15, scope, overrides, pathArray, logger);
         
            P = obj.getParam();
            
            % Pulse generator and Black Box Zero Seeker instances
            testName = ['TestModes.', P.pulseGeneratorMode];
            obj.PulseGenerator = feval(testName, b15, scope, obj.Params, ...
                obj.getFullPath());
            if isa(obj.PulseGenerator,'TestModes.PulseTrainDescVBlock')
                obj.Transient=TestModes.SampleTransient(b15,scope,obj.Params,obj.getFullPath(),logger);
                obj.Transient.PulseGenerator=obj.PulseGenerator;
                obj.Transient.NoFig=true;
            end
            
        end
    end
    
    methods (Access = protected)
        function runExp(obj)
            % RUN Execution loop
            if isa(obj.PulseGenerator,'TestModes.PulseTrainDescVBlock')
                obj.runBlockServo(); return;
            end
            [P, G] = obj.getParam();
            if P.is_resetting || isempty(obj.BBZS)
                obj.initialize_BBZS();
            else
                obj.BBZS.refresh_step_limit();
            end
            obj.Results.set(feedbackGain=P.feedback_gain,feedbackDirection=obj.BBZS.PlantDirection);

            % Initialize SMU
            obj.B1500.initialize_SMU([G.D, G.Offset_channel], P.toStruct());
            source_params = struct();
            source_params(1).type = 'V';
            source_params(1).channel = G.D;
            source_params(1).range = P.VRange;
            source_params(1).value = P.VRead;
            source_params(1).comp = 0.1;
            source_params(2).type = 'I';
            source_params(2).channel = G.Offset_channel;
            source_params(2).range = P.IRange;
            source_params(2).value = P.IOffset;
            source_params(2).comp = P.VComp;
            obj.B1500.smooth_force(20, source_params);

            % MSO44 settings
            P.vertical_scale = obj.Scope.setVertical(P.chIdx, ...
                P.vertical_scale);
            horizontalParams = obj.Scope.setHorizontal(P.horizontal_scale, ...
                P.sample_rate,P.horizontal_position);
            P.horizontal_window = horizontalParams.scale * 10;% Seconds
            P.sample_rate = horizontalParams.sample_rate; % MS/s
            P.record_length =  horizontalParams.record_length;
            obj.Scope.setTriggerEdge();
            if P.FastFrame_count > 1
                obj.Scope.setupHighResFastFrame(P.FastFrame_count);
            else
                obj.Scope.setAcquisitionMode();
                obj.Scope.configFastFrame(false);
            end

            % Start Measurement
            is_done = false;
            idx = 0;
            y_limit = P.vertical_scale * 5;
            obj.Results.set( ...
                voltageCap = y_limit, ...
                paramDisplay = P.name_display, ...
                sequence = struct() ...
            );
            while ~is_done
                idx = idx + 1;
                obj.Scope.start();
                fprintf('Sending pulses under %s = %E%s\n', ...
                    P.field_name, P.Servo, P.name_display(end-1));
                obj.PulseGenerator.run();
                obj.Scope.waitForUnloading();
                % obj.Scope.waitForTrigger();
                obj.Scope.stop();
                
                % Get waveforms
                if P.all_frames
                    waveforms = obj.Scope.getWaveform(P.chIdx, ...
                        1:P.FastFrame_count);
                    y_sequence = mean(waveforms.voltageMatrix, 1)';
                    y_boundary = [min(waveforms.voltageMatrix, [], 1); ...
                        max(waveforms.voltageMatrix, [], 1)]';
                else
                    waveforms = obj.Scope.getWaveform(P.chIdx, ...
                        P.FastFrame_count);
                    y_sequence = mean(waveforms.voltageMatrix);
                    y_boundary = [min(waveforms.voltageMatrix); ...
                        max(waveforms.voltageMatrix)];
                end

                obj.Results.sequence(idx).voltageSequence = y_sequence;
                obj.Results.sequence(idx).voltageBoundary = y_boundary;
                obj.Results.sequence(idx).parameterServo = P.Servo;

                [P.Servo, is_done, target_servo, predicted_y_seq, max_valid_length] = ...
                    obj.BBZS.step(y_sequence, y_limit);
                obj.PulseGenerator.update_parameter(P.field_name, P.Servo);
                % For faster run DescV mode V_back:
                % obj.PulseGenerator.update_waveform('V_peak', P.Servo, 3); 

                obj.Results.sequence(idx).predictedSequence = predicted_y_seq;
                obj.Results.sequence(idx).parameterNext = P.Servo;

                obj.updateMonitor();
            end
            
            obj.Results.set( ...
                paramTarget = target_servo, ...
                maxLength = max_valid_length, ...
                predictedSequence = predicted_y_seq ...
            );
            obj.PulseGenerator.update_parameter(P.field_name, target_servo);

            fprintf('Steady state found!\n');
            fprintf('Steady state parameter %s = %E%s\n', P.field_name, ...
                obj.Results.paramTarget, P.name_display(end-1));
            if ~isnan(obj.Results.maxLength)
                fprintf('Steady state valid sequence length maximum = %d \n', floor(obj.Results.maxLength));
            end
            obj.updateMonitor();
            obj.saveMonitor();
            
            % Safely shutdown
            obj.B1500.smooth_zero(20, [G.Offset_channel, G.D]);
            obj.B1500.shutdown(true);

        end
    end

    methods (Access=private)
        function runBlockServo(obj)
            [P,G]=obj.getParam();
            assert(strcmp(P.field_name,'V_back'),'PulseParamServo:BlockField','Block servo supports V_back.');
            BP=obj.PulseGenerator.getParam();
            assert(BP.back_enabled && ~BP.skip_meas,'PulseParamServo:BlockConfig','Back pulse required.');
            width=BP.meas_t_pulse;
            if P.is_resetting || isempty(obj.BBZS), obj.initialize_BBZS();
            else, obj.BBZS.refresh_step_limit(); end
            obj.Results.set(feedbackGain=P.feedback_gain,feedbackDirection=obj.BBZS.PlantDirection);
            obj.Transient.update_parameter(mode='source',conductance=P.conductance,VRead=P.VRead, ...
                chIdx=P.chIdx,vertical_scale=P.vertical_scale,sample_rate=P.sample_rate, ...
                FastFrame_count=P.FastFrame_count,all_frames=true,skip_init_shutdown=false, ...
                ADCIntMode=P.ADCIntMode,ADCFactor=P.ADCFactor,IRange=P.IRange, ...
                VRange=P.VRange,VComp=P.VComp,vertical_reference_peak=NaN,vertical_reference_window=NaN);
            obj.Results.set(voltageCap=5*P.vertical_scale,paramDisplay=P.name_display, ...
                errorThreshold=P.error_threshold,lowerBound=P.lower_bound,upperBound=P.upper_bound, ...
                targetLength=P.target_length,sequence=struct([]));
            done=false; idx=0;
            while ~done
                idx=idx+1;
                obj.PulseGenerator.update_parameter(meas_t_pulse=width,repeat=P.FastFrame_count);
                obj.Transient.run(); R=obj.Transient.Results; TP=obj.Transient.getParam();
                volts=(R.currentMatrix(R.endSampleIndices,:)+TP.IOffset)*G.TIA_gain;
                if ~P.all_frames, volts=volts(:,end); end
                y=mean(volts,1)'; boundary=[min(volts,[],1);max(volts,[],1)]';
                used=P.Servo; cap=R.voltageCap;
                [P.Servo,done,target,predicted,length]=obj.BBZS.step(y,cap);
                status=obj.BBZS.LastStep;
                reason=status.reason;
                if P.stop_at_bound && TestModes.PulseParamServo.needsSteadyRefresh(P,used,status)
                    done=true; target=used; P.Servo=used; reason='bound_unconverged';
                end
                item=struct(voltageSequence=y,voltageBoundary=boundary,parameterServo=used, ...
                    predictedSequence=predicted,parameterNext=P.Servo,captureRun=idx, ...
                    triggerSafety=R.triggerSafety,timeAlignment=R.timeAlignment,convergence=status, ...
                    terminationReason=reason);
                if idx==1, obj.Results.sequence=item;
                else, obj.Results.sequence(idx)=item; end
                obj.Results.voltageCap=cap;
                obj.PulseGenerator.update_parameter(P.field_name,P.Servo);
                obj.saveData(); obj.updateMonitor();
            end
            obj.Results.set(paramTarget=target,maxLength=length,predictedSequence=predicted, ...
                converged=status.converged,terminationReason=reason);
            obj.PulseGenerator.update_parameter(P.field_name,target);
            obj.updateMonitor(); obj.saveMonitor();
        end
    end

    methods
        function initialize_BBZS(obj)
            % Run BBZS initilization
            P = obj.getParam();
            P.set( ...
                horizontal_scale = P.horizontal_window / 10, ... % Seconds per division
                record_length = P.horizontal_window * P.sample_rate, ...
                IOffset = -P.conductance * P.VRead ... % A
            );

            while P.IOffset <= -1e-4
                error('VoltageServo:ParameterError', 'Too large VRead -> offset current out of range.');
            end

            P.set(Servo = P.start_point);
            obj.PulseGenerator.update_parameter(P.field_name, P.start_point);

            obj.BBZS = TestModes.PulseParamServo.createFeedback(P);
        end
    end
    
    methods (Static)
        function yes=needsSteadyRefresh(P,used,status)
            % Only a MEASURED bound, never merely a proposed next step.
            tol=32*eps(max([1,abs(P.lower_bound),abs(P.upper_bound)]));
            atBound=abs(used-P.lower_bound)<=tol || abs(used-P.upper_bound)<=tol;
            acceptable=status.converged;
            if all(isfield(status,{'physicallyClose','feature','maxLength'}))
                acceptable=acceptable || (status.physicallyClose && ...
                    abs(status.feature)<=P.error_threshold && status.maxLength>P.target_length);
            end
            yes=atBound && ~acceptable;
        end

        function seeker=createFeedback(P)
            % Shared controller with configurable signed gain; original positive default.
            gain=1e-4;
            if (isstruct(P) && isfield(P,'feedback_gain')) || ...
                    (~isstruct(P) && isprop(P,'feedback_gain'))
                gain=P.feedback_gain;
            end
            assert(isnumeric(gain) && isscalar(gain) && isreal(gain) && isfinite(gain) && gain~=0, ...
                'PulseParamServo:FeedbackGain','feedback_gain must be a finite nonzero real scalar.');
            if P.all_frames, blockSize=100; else, blockSize=1; end
            seeker=Utils.BlackBoxZeroSeeker(P.start_point, ...
                P.lower_bound,P.upper_bound,blockSize,P.error_threshold, ...
                [],P.max_steps,'MPC',[],gain,P.target_length);
        end
    end

    methods (Static)
        function plotResults(ax, results)
            if ~isfield(results,'sequence') || isempty(results.sequence) || ...
                    ~isfield(results.sequence,'voltageSequence'), return; end
            Q=results.sequence; color=[.8 .15 .1]; controlColor=[.05 .3 .75];
            yyaxis(ax,'left'); hold(ax,'on'); pos=0; lastResidual=NaN;
            meanHandle=[]; measured=[]; envelope=[NaN NaN];
            for k=1:numel(Q)
                y=Q(k).voltageSequence(:)*1e3;
                if isempty(y), continue; end
                x=pos+(1:numel(y)); boundary=Q(k).voltageBoundary*1e3;
                if size(boundary,1)==numel(y) && size(boundary,2)==2
                    envelope=[min(boundary(:)) max(boundary(:))];
                end
                h=plot(ax,x,y,'Color',color,'LineStyle','-','Marker','none','LineWidth',1.3,'DisplayName','Measured residual');
                if isempty(meanHandle), meanHandle=h; else, h.HandleVisibility='off'; end
                if k>1 && numel(Q)<=20, xline(ax,pos+.5,':','HandleVisibility','off'); end
                lastResidual=mean(y,'omitnan'); measured=[measured;y]; pos=pos+numel(y); %#ok<AGROW>
            end
            if isfield(results,'errorThreshold')
                yline(ax,results.errorThreshold*1e3,'--','Color',[.4 .4 .4],'HandleVisibility','off');
                yline(ax,-results.errorThreshold*1e3,'--','Color',[.4 .4 .4],'HandleVisibility','off');
            end
            yline(ax,0,':','HandleVisibility','off');
            if isfield(results,'errorThreshold'), measured=[measured;[-1;1]*results.errorThreshold*1e3]; end
            measured=measured(isfinite(measured));
            if ~isempty(measured)
                low=min(measured); high=max(measured); pad=max(.1,.08*(high-low));
                ylim(ax,[low-pad high+pad]);
            end
            ylabel(ax,'Residual scope voltage (mV)','Interpreter','none'); ax.YColor=color;
            yyaxis(ax,'right'); hold(ax,'on'); pos=0;
                values=[Q.parameterServo];
                label=results.paramDisplay;
            for k=1:numel(Q)
                n=numel(Q(k).voltageSequence); if n==0, continue; end
                h=plot(ax,pos+(1:n),repmat(values(k),1,n),'Color',controlColor,'LineStyle','-','Marker','none','LineWidth',1.5);
                if k==1, h.DisplayName='Applied control'; else, h.HandleVisibility='off'; end
                pos=pos+n;
            end
            finiteValues=values(isfinite(values));
            if ~isempty(finiteValues)
                low=min(finiteValues); high=max(finiteValues);
                pad=max(.01,.05*max([abs(low),abs(high),high-low]));
                ylim(ax,[low-pad high+pad]);
            end
            ylabel(ax,label,'Interpreter','latex'); ax.YColor=controlColor;
            xlabel(ax,'Captured frame number (batch boundaries dotted)','Interpreter','none');
            if pos>1, xlim(ax,[1 pos]); end
            state='feedback';
            if isfield(results,'terminationReason'), state=char(results.terminationReason); end
            if isfield(results,'maxLength'), state=sprintf('%s | valid length %.0f frames',state,results.maxLength); end
            title(ax,sprintf('Back servo: %s | %d batches',state,numel(Q)),'Interpreter','none');
            subtitle(ax,sprintf('Last mean %.3f mV | raw envelope [%.1f, %.1f] mV | dashed: acceptance band', ...
                lastResidual,envelope),'Interpreter','none');
            grid(ax,'on'); legend(ax,'show','Location','best','Interpreter','none');
            hold(ax,'off'); yyaxis(ax,'left'); hold(ax,'off');
        end
    end
end
