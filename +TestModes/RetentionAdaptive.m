classdef RetentionAdaptive < TestModes.BaseMode
    % Measure wide-window retention using a common initial reference and the existing BBZS back-pulse servo.
    %{
    PROTOCOL
      Start once with FindSteadyState and save the measured conductance_ref.
      Every window/recovery then SetConductance(ref) -> FindSteadyState, using
      the actual local G_ss for frame selection in legacy full-record capture.
      response_only=false preserves legacy diagnostic capture. When true,
      formal gate/source share the pre-rise sampling policy and save the
      requested stimulus response and pre-rise samples separately.
      Gate averages every acquired frame using VZero on D, and shares the
      first source batch size. Separate FindSteadyState and PulseParamServo
      preparations use their own diagnostics. Gate and first source reuse
      G_ss, VRead and V_back from successful preparation. Later back-enabled
      windows fit their V_back using the carried G_ss and VRead. Formal source
      judges response frames by finite/unclipped data. Source delta subtracts
      each frame's own current immediately before the programmed gate rise.
      With response_only=true, repeated later windows leave at least one
      complete record after capture to rearm, in addition to normal slack.
      Each shot is ONLY block_counts(w) identical descending blocks -> one
      base_time at V_base -> meas. No pre pulse or separate warmup stage.
      batch_counts(w)>1: one back pulse and adaptive V_base end diagnostic; existing
      PulseParamServo.createFeedback / Utils.BlackBoxZeroSeeker MPC updates
      V_back between batches from end-at-base residual voltages. The validated
      controller/constants are unchanged. All initially valid frames count.
      batch_counts(w)=1: automatically omit back AND encoded return, run one
      terminal shot, recondition before the next. No long_window_threshold or
      global no_back flag. Last small batch of a multi-frame window retains back.

    PARAMETERS (.self; seconds, volts, siemens)
      Current defaults: V_base=0, V_desc=2.5, V_meas_list=.2 (relative to V_base).
      horizontal_windows=[.0004 .4 400] requested meas plateau durations.
      target_counts=[10000 10 1], batch_counts=[1000 10 1], block_counts=[10 100 1000].
      All three stages copy the complete SampleTransient pulse template, with
      matching per-window block_counts. Only skip_meas, V_back and repeat differ.
      conditioning_block_budget=[] keeps each controller's FastFrame_count;
      otherwise repeat=round(budget/block_counts(w)) for FSS and Servo. At least
      two frames are required for drift estimation. Dashboard uses50 x20=1000.
      Legacy steady_block_counts may only be empty or equal block_counts.
      These counts and max_batches/max_window_seconds accept a
      scalar or one value per window. base_time=.004, baseline_guard=50us.
      baseline_estimator='leading' uses min_baseline_points=8 leading raw
      points, allowed past meas rise. Opt-in 'time_bins' uses that many bins
      across all real pre-meas points; sparse pre-meas data fall back to leading
      points without raising sample rate or extending base_time. End quality
      uses bins across the guarded tail. G is the mean of all selected raw points;
      noise/drift describe bin means. Raw standard deviation and bin metadata are saved.
      target_record_length=5000 (post-edge density), never raised for base_time.
      End dwell grows with actual scope sample interval to contain >=that many
      real post-back points. baseline_guard excludes end-diagnostic edges only.
      conductance_ref=NaN: optional initial preset only; ALWAYS replaced by
      initial measured reference, fixed across all voltages/windows afterward.
      conductance_tolerance_rel=.01 / abs=1uS for per-frame initial selection;
      baseline_std_max=50uS, baseline_drift_max=50uS for initial/end estimate quality.
      recovery_tolerance_rel=.05 / abs=5uS: final recovered conductance outside
      this band immediately triggers preset+FSS before another batch. At servo
      bounds use the tighter initial acceptance band; invalid end data recover.
      recover_after_empty=3, max_recoveries=5 are additional failure limits;
      check_minimum_time_budget=false (dashboard true) rejects impossible
      window budgets before any GateCheck/conditioning pulses. The lower bound
      includes earliest consecutive FSS acceptance plus one unrounded source
      batch; preset/IO/arming/extra attempts need additional margin.
      max_batches=30,max_window_seconds=20000 checked between
      calls. steady_attempts=3,steady_min_length=30. steady_max_seconds
      bounds the entire steady-state stage across attempts at instrument checkpoints. V_meas_diff=-.2 shapes the
      auto back start if .PulseParamServo.self.start_point=NaN.
      Each V_meas first runs the COMPLETE PulseParamServo at the smallest window,
      then gate_count=10000 gate shots, then source windows. Servo paramTarget seeds
      gate and EVERY source window; subsequent source feedback stays local.
      Servo uses the original BBZS factory, at most5 full continuation runs;
      required stable length=max(configured target_length,window batch size).
      For back-enabled gate shots, preset and verify a local steady state once
      after Servo, then reuse G_ss and VRead across FastFrame batches. A terminal
      shot without a back pulse still reconditions before each shot.
      At a measured servo bound without natural convergence, return early,
      preset the fixed common reference and rerun FindSteadyState to update LOCAL
      G_ss/VRead, then restart the servo/controller from the configured initial
      back value. At most4 such recoveries within5 runs. The common reference
      remains fixed. preparation.runs saves G_ss_used/VRead_used; recoveries saves
      trigger, old/new G_ss, reference and complete steady result. Hardware/transfer
      exceptions still stop without automatic pulse retries.
      Failure stops before gate/source and retains preparation.runs diagnostics.
      gate_count=0 skips gate ONLY; full servo still runs. gate_check obtains VZero.
      max_attempts is removed (explicit migration error); attempts remains a saved
      observed shot count, without a separate limit. max_batches bounds collection.
      .PulseParamServo.self supplies existing start_point/lower_bound/upper_bound,
      all_frames/error_threshold/max_steps/target_length controller settings.
      .SampleTransient.PulseTrainDescVBlock.self supplies descending shape,
      loadZ, t_edge, back_t_pulse; parent owns voltage endpoints/counts/back flag.

    VERTICAL RANGE
      min_vertical_scale=.020 V/div is a shared hard floor for initial/recovery
      FindSteadyState, preparation servo, gate and all source windows. Parent
      owns/passes this value; actual hardware read-back must satisfy it.
      First source window of EACH V_meas and smallest-window gate use the initial
      SampleTransient.vertical_scale (default .01V/div), bounded below by
      min_vertical_scale. Later source windows
      use previous-window RAW scope-voltage extrema, including rejected frames,
      not average current: volts=(currentMatrix+IOffset)*TIA_gain.
      Select the largest peak/effective_window across prior batches, then
      required V/div=peak*(new effective meas width / prior effective width)/2.
      Round UP to1mV/div and verify actual read-back >=required. Extrema target
      central +/-2 divisions, leaving3 divisions to either vertical boundary.
      Recheck after horizontal rounding. Source range
      evidence is not shared across V_meas values or with gate acquisitions.
      Clipped response frames remain rejected; double the scale floor for the next batch
      under existing attempt/time limits. Saved batches contain raw extrema,
      scopeClipped, and verticalSelection with reference/request/read-back.

    PLOT
      Log-time source current change and gate current use independent nA axes.
      Solid source traces show accepted N, status and requested/actual windows;
      dashed gate traces show all captured N. At most5000 display points per
      window; full means, counts and raw records remain saved.

    TIMEBASE / OUTPUT
      Instrument-rounded timebase may extend the physical meas pulse; requested
      window and effective_window plus requestedScope/actualScope/preamble are
      saved per raw group and batch. Multi-frame shots reserve at least1/2
      record durations AFTER delayed record end before the next trigger, using
      automatic uncaptured V_base padding. First-point offset from meas rise is
      saved in timeAlignment; plots/joins retain this actual meas-relative axis.
      Repeated groups with different lengths/
      rates are interpolated onto the first group's REQUESTED response grid,
      without extrapolation; pointCounts exposes coverage. Source raw data,
      including rejected frames and end diagnostics, stay under SampleTransient.
      With leading/fallback points, G_pre can include early meas response.
      Save baseline indices/times/pre-meas count and end dwell/
      sample count/times, so overlap with meas and end coverage are auditable.
      Results: conductanceRef, reference, windows (G_ss, meanCurrent,
      meanDeltaCurrent, pointCounts, attempts, status, batches with initial/end
      conductance, acceptance reasons, recovery trigger and original MPC outputs),
      gate, combined (time-mask joins with window provenance), complete.
      Plot uses each trace's actual axis, with <=5000 displayed points/window.
      No instrument execution is needed for compile/select/aggregate tests.
      main_exp enables global.gateSafetyEnabled and overrides slow DC gate
      checks, descending spacing and SetConductance widths for the2.5V /
      200us per sliding1ms policy. See Utils.GateSafety for exact scope.
    %}
    properties
        Steady
        Servo
        Transient
        Gate
        CaptureRun = 0
        InitialBackStart = []
        InitialVerticalScale = NaN
        PulseTemplate = []
    end
    methods (Static)
        function D=default_param_list()
            D.self=struct( ...
                V_meas_list=0.2, ...
                V_base=0, ...
                V_desc=2.5, ...
                horizontal_windows=[4e-4 4e-1 4e2], ...
                target_counts=[1e4 10 1], ...
                batch_counts=[1e3 10 1], ...
                block_counts=[10 100 1000], ...
                steady_block_counts=[], ...
                conditioning_block_budget=[], ...
                target_record_length=5000, ...
                response_only=false, ...
                response_prerise_points=8, ...
                min_vertical_scale=20e-3, ... % V/div, common hard floor for all acquisition stages
                base_time=4e-3, ...
                baseline_guard=50e-6, ...
                min_baseline_points=8, ...
                baseline_estimator='leading', ...
                conductance_ref=NaN, ...
                conductance_tolerance_rel=.01, ...
                conductance_tolerance_abs=1e-6, ...
                baseline_std_max=50e-6, ...
                baseline_drift_max=50e-6, ...
                recovery_tolerance_rel=.05, ...
                recovery_tolerance_abs=5e-6, ...
                V_meas_diff=-.0, ...
                max_batches=30, ...
                max_window_seconds=20000, ...
                check_minimum_time_budget=false, ...
                max_recoveries=5, ...
                recover_after_empty=3, ...
                steady_attempts=3,steady_max_seconds=600, ...
                steady_min_length=30, ...
                gate_count=1e4, ...
                gate_check=true);
            D.global=struct(S=6,D=7,Offset_channel=8,TIA_gain=1e4);
            D.FindSteadyState.self=struct(pulseGeneratorMode='PulseTrainDescVBlock', ...
                conductance_start_point=2e-3,VRead=.02,is_resetting=true, ...
                FastFrame_count=100,target_length=30);
            D.FindSteadyState.PulseTrainDescVBlock.self=struct(skip_meas=true, ...
                repeat=100,trigger_state=1);
            D.SampleTransient.self=struct(pulseGeneratorMode='PulseTrainDescVBlock', ...
                all_frames=true,skip_init_shutdown=false,VRead=.02);
            D.SampleTransient.PulseTrainDescVBlock.self=struct(skip_meas=false, ...
                base_time=5e-3,repeat=1,trigger_state=1);
            D.PulseParamServo.self=struct(pulseGeneratorMode='PulseTrainDescVBlock', ...
                FastFrame_count=100,start_point=NaN,lower_bound=-2,upper_bound=2, ...
                all_frames=true,error_threshold=5e-3,max_steps=20,target_length=30);
        end

        function [accepted,Q]=selectFrames(time,current,Gref,Vread,P,cap,yIncr,offset,T,preRise)
            t=time(:); n=size(current,2);
            if isfield(P,'response_only') && P.response_only
                assert(nargin>=10 && ~isempty(preRise) && size(preRise,2)==n, ...
                    'RetentionAdaptive:Prerise','A measured baseline is required for each source frame.');
                clipped=any(abs((current+offset)*P.TIA_gain)>=cap-2*abs(yIncr),1) | ...
                    any(abs((preRise+offset)*P.TIA_gain)>=cap-2*abs(yIncr),1);
                finite=all(isfinite(current),1) & all(isfinite(preRise),1);
                accepted=finite & ~clipped;
                reason=repmat({''},1,n);
                reason(clipped)={'clipped'};
                reason(~finite)={'nonfinite'};
                unknown=nan(1,n);
                Q=struct(G_pre=unknown,baselineStd=unknown,baselineDrift=unknown, ...
                    baselineCurrent=mean(preRise,1),accepted=accepted,reason={reason}, ...
                    tolerance=NaN,G_end=unknown,endStd=unknown,endDrift=unknown,endValid=false(1,n), ...
                    baselineSampleIndices=[],baselineSampleTimes=[],baselineBeforeMeasCount=0, ...
                    baselineStatistics=struct(method='same_frame_prerise',rawPointCount=size(preRise,1)),endStatistics=struct(), ...
                    endSampleCount=0,endSampleTimes=[]);
                return
            end
            estimator='leading';
            if isfield(P,'baseline_estimator'), estimator=P.baseline_estimator; end
            initial=TestModes.SampleTransient.initialSampleIndices(t,T,P.min_baseline_points,estimator);
            [g,noise,drift,baseline,initialStats]=TestModes.RetentionAdaptive.estimateStats( ...
                t,current,Vread,initial,P,strcmp(estimator,'time_bins') && all(t(initial)<0));
            tol=max(P.conductance_tolerance_abs,P.conductance_tolerance_rel*abs(Gref));
            use=t>=T.baseline_interval(1) & t<T.plateau_end-T.meas_start;
            clipped=any(abs((current(use,:)+offset)*P.TIA_gain)>=cap-2*abs(yIncr),1);
            finite=all(isfinite(current),1);
            near=abs(g-Gref)<=tol; quiet=noise<=P.baseline_std_max;
            stable=abs(drift)<=P.baseline_drift_max;
            accepted=finite & ~clipped & near & quiet & stable;
            reason=repmat({''},1,n);
            for k=1:n
                if ~finite(k), reason{k}='nonfinite';
                elseif clipped(k), reason{k}='clipped';
                elseif ~near(k), reason{k}='conductance';
                elseif ~quiet(k), reason{k}='baseline_noise';
                elseif ~stable(k), reason{k}='baseline_drift';
                end
            end
            endG=nan(1,n); endStd=endG; endDrift=endG; endValid=false(1,n); tail=[]; endStats=struct();
            if T.back_enabled
                [endG,endStd,endDrift,~,tail,endStats]=TestModes.RetentionAdaptive.baseStats( ...
                    t,current,Vread,T.tail_interval,P);
                endClipped=any(abs((current(tail,:)+offset)*P.TIA_gain)>=cap-2*abs(yIncr),1);
                endValid=numel(tail)>=P.min_baseline_points & isfinite(endG) & endStd<=P.baseline_std_max & ...
                    abs(endDrift)<=P.baseline_drift_max & ~endClipped;
            end
            Q=struct(G_pre=g,baselineStd=noise,baselineDrift=drift,baselineCurrent=baseline, ...
                accepted=accepted,reason={reason},tolerance=tol,G_end=endG, ...
                endStd=endStd,endDrift=endDrift,endValid=endValid, ...
                baselineSampleIndices=initial,baselineSampleTimes=t(initial), ...
                baselineBeforeMeasCount=nnz(t(initial)<0), ...
                baselineStatistics=initialStats,endStatistics=endStats, ...
                endSampleCount=numel(tail),endSampleTimes=t(tail));
        end

        function [g,noise,drift,baseline,indices,info]=baseStats(t,current,read,interval,P)
            % End recovery must use actual post-back points, never earlier response.
            indices=find(t>=interval(1)+P.baseline_guard & t<=interval(2)-P.baseline_guard);
            bins=isfield(P,'baseline_estimator') && strcmp(P.baseline_estimator,'time_bins');
            [g,noise,drift,baseline,info]=TestModes.RetentionAdaptive.estimateStats(t,current,read,indices,P,bins);
        end

        function [g,noise,drift,baseline,info]=estimateStats(t,current,read,indices,P,useBins)
            % Raw waveforms stay untouched; time bins estimate slow baseline stability.
            info=struct(method='raw_points',rawPointCount=numel(indices),binCounts=[],binTimes=[],rawStd=[]);
            info.rawStd=std(current(indices,:),0,1)/abs(read);
            if ~useBins || numel(indices)<P.min_baseline_points
                [g,noise,drift,baseline]=TestModes.RetentionAdaptive.pointStats(t,current,read,indices);
                return;
            end
            n=P.min_baseline_points; edges=round(linspace(0,numel(indices),n+1));
            x=zeros(n,1); b=zeros(n,size(current,2)); counts=zeros(n,1); times=zeros(n,2);
            for k=1:n
                ii=indices(edges(k)+1:edges(k+1));
                x(k)=mean(t(ii)); b(k,:)=mean(current(ii,:),1);
                counts(k)=numel(ii); times(k,:)=[t(ii(1)) t(ii(end))];
            end
            [~,noise,drift]=TestModes.RetentionAdaptive.pointStats(x,b,read,1:n);
            baseline=mean(current(indices,:),1); g=baseline/read;
            if n>1
                drift=drift*(t(indices(end))-t(indices(1)))/(x(end)-x(1));
            end
            info.method='time_bins'; info.binCounts=counts; info.binTimes=times;
        end

        function [g,noise,drift,baseline]=pointStats(t,current,read,indices)
            assert(isfinite(read) && read~=0,'RetentionAdaptive:ReadVoltage','Nonzero VRead required.');
            if isempty(indices)
                g=nan(1,size(current,2)); noise=g; drift=g; baseline=g; return;
            end
            b=current(indices,:); x=t(indices); x=x-mean(x);
            baseline=mean(b,1); g=baseline/read; noise=std(b,0,1)/abs(read);
            if numel(indices)>1
                drift=(x.'*(b-baseline))/sum(x.^2)*(max(x)-min(x))/read;
            else
                drift=zeros(size(g));
            end
        end

        function seconds=minimumWindowSeconds(P,F,B)
            % Lower bound only: ideal unrounded source time, earliest possible
            % consecutive FSS acceptance; transfer/arming/preset time is extra.
            n=numel(P.horizontal_windows); seconds=zeros(1,n);
            iterations=max(4,F.min_steps)+F.stable_batches-1;
            assert(F.max_steps>=iterations,'RetentionAdaptive:TimeBudget', ...
                'Steady max_steps cannot reach min_steps plus the required stable streak.');
            for wi=1:n
                cfg=B; cfg.V_rest=P.V_base;
                cfg.desc_V_up_start=P.V_base+P.V_desc; cfg.desc_V_dn_start=P.V_base-P.V_desc;
                cfg.base_time=P.base_time;
                cfg.block_repeat=TestModes.RetentionAdaptive.steadyBlocks(P,wi);
                cfg.skip_meas=true;
                cfg.repeat=TestModes.RetentionAdaptive.conditioningRepeat(P,wi,F.FastFrame_count);
                conditioning=TestModes.PulseTrainDescVBlock.compile(cfg);
                cfg.skip_meas=false;
                cfg.block_repeat=TestModes.RetentionAdaptive.atWindow(P.block_counts,wi,n,'block_counts');
                batch=TestModes.RetentionAdaptive.atWindow(P.batch_counts,wi,n,'batch_counts');
                target=TestModes.RetentionAdaptive.atWindow(P.target_counts,wi,n,'target_counts');
                cfg.repeat=min(batch,target); cfg.back_enabled=batch>1;
                cfg.V_meas=P.V_base+P.V_meas_list(1); cfg.V_back=P.V_base;
                cfg.meas_t_pulse=P.horizontal_windows(wi);
                source=TestModes.PulseTrainDescVBlock.compile(cfg);
                seconds(wi)=iterations*conditioning.Timing.total_time+source.Timing.total_time;
            end
        end

        function blocks=steadyBlocks(P,wi)
            n=numel(P.horizontal_windows);
            blocks=TestModes.RetentionAdaptive.atWindow(P.block_counts,wi,n,'block_counts');
            validateattributes(blocks,{'numeric'},{'scalar','real','finite','integer','positive'});
            if ~isempty(P.steady_block_counts)
                old=TestModes.RetentionAdaptive.atWindow(P.steady_block_counts,wi,n,'steady_block_counts');
                assert(old==blocks,'RetentionAdaptive:StageMismatch', ...
                    'steady_block_counts must match block_counts; configure the common block_counts instead.');
            end
        end

        function count=conditioningRepeat(P,wi,fallback)
            count=fallback;
            if ~isempty(P.conditioning_block_budget)
                validateattributes(P.conditioning_block_budget,{'numeric'}, ...
                    {'scalar','real','finite','integer','positive'});
                count=round(P.conditioning_block_budget/TestModes.RetentionAdaptive.steadyBlocks(P,wi));
            end
            assert(isfinite(count) && count==fix(count) && count>=2, ...
                'RetentionAdaptive:ConditioningRepeat', ...
                'Conditioning needs >=2 frames to estimate drift; increase budget or reduce common block_counts.');
        end

        function cfg=windowPulse(P,template,vi,wi,count,back,enabled)
            % One complete template, never a selective copy of child defaults.
            cfg=template; cfg.V_rest=P.V_base;
            cfg.desc_V_up_start=P.V_base+P.V_desc; cfg.desc_V_dn_start=P.V_base-P.V_desc;
            cfg.V_meas=P.V_base+P.V_meas_list(vi); cfg.V_back=back;
            cfg.meas_t_pulse=P.horizontal_windows(wi); cfg.base_time=P.base_time;
            cfg.block_repeat=TestModes.RetentionAdaptive.steadyBlocks(P,wi);
            cfg.back_enabled=enabled; cfg.repeat=count; cfg.skip_meas=false;
        end

        function value=atWindow(list,index,n,name)
            assert(isvector(list) && (isscalar(list)||numel(list)==n), ...
                'RetentionAdaptive:WindowParameter','%s must be scalar or match windows.',name);
            value=list(min(index,numel(list)));
        end

        function [total,delta,counts]=accumulate(grid,t,current,baseline,total,delta,counts)
            % Only interpolate within actual coverage. No zero padding/extrapolation.
            if isempty(current), return; end
            sample=interp1(t(:),current,grid(:),'linear',NaN);
            relative=sample-baseline; valid=isfinite(sample);
            sample(~valid)=0; relative(~valid)=0;
            total=total+sum(sample,2); delta=delta+sum(relative,2);
            counts=counts+sum(valid,2);
        end
    end
    methods
        function obj=RetentionAdaptive(b15,scope,overrides,pathArray,logger)
            if nargin<5, logger=[]; end
            if nargin<4, pathArray={}; end
            if nargin<3, overrides=struct(); end
            obj@TestModes.BaseMode(b15,scope,overrides,pathArray,logger);
            obj.Steady=TestModes.FindSteadyState(b15,scope,obj.Params,obj.getFullPath(),logger);
            obj.Transient=TestModes.SampleTransient(b15,scope,obj.Params,obj.getFullPath(),logger);
            obj.Transient.NoFig=true;
            obj.Servo=TestModes.PulseParamServo(b15,scope,obj.Params,obj.getFullPath(),logger);
            obj.Servo.NoFig=true;
            obj.Gate=TestModes.GateCheck(b15,scope,obj.Params,obj.getFullPath(),logger);
        end
    end
    methods (Access=protected)
        function runExp(obj)
            P=obj.getParam(); obj.validateConfig(P);
            if isempty(obj.PulseTemplate)
                B=obj.Transient.PulseGenerator.getParam(); obj.PulseTemplate=B.toStruct();
            end
            if isnan(obj.InitialVerticalScale)
                transientParam=obj.Transient.getParam();
                obj.InitialVerticalScale=transientParam.vertical_scale;
            end
            obj.Results.set(windows=struct([]),gate=struct([]),preparation=struct([]),combined=struct([]),complete=false);
            cleanup=onCleanup(@()obj.stopHardware());
            if P.gate_check
                obj.Gate.run(); obj.Transient.update_parameter(VZero=obj.Gate.Results.VZero);
            end
            if isempty(obj.InitialBackStart)
                S=obj.getParam('PulseParamServo'); obj.InitialBackStart=S.start_point;
            end
            initialPreset=P.conductance_ref;
            [ref,read]=obj.findSteady(1,initialPreset,1);
            P.set(conductance_ref=ref);
            obj.Results.set(conductanceRef=ref,reference=struct(conductance=ref,VRead=read, ...
                initialPreset=initialPreset,steadyResult=obj.Steady.Results.toStruct()));
            obj.pushParamSnapshot(); obj.saveData();
            for vi=1:numel(P.V_meas_list)
                if vi==1, gss=ref; else, [gss,read]=obj.findSteady(1,P.conductance_ref,vi); end
                [back,gss,read]=obj.prepareBack(vi,gss,read,1);
                if P.gate_count>0
                    gate=obj.collectGate(vi,back,gss,read);
                    if isempty(obj.Results.gate), obj.Results.gate=gate;
                    else, obj.Results.gate(end+1)=gate; end
                    obj.saveData();
                end
                for wi=1:numel(P.horizontal_windows)
                    [record,gss,read]=obj.collectWindow(vi,wi,back,gss,read);
                    obj.updateMonitor(); obj.saveData();
                    if ~strcmp(record.status,'complete'), return; end
                end
            end
            obj.Results.combined=obj.combineWindows(); obj.Results.complete=true;
            obj.updateMonitor(); obj.saveMonitor(); obj.saveData();
        end
    end
    methods (Access=private)
        function [record,gss,read]=collectWindow(obj,vi,wi,back,gss,read)
            [P,G]=obj.getParam(); n=numel(P.horizontal_windows);
            target=obj.atWindow(P.target_counts,wi,n,'target_counts');
            batch=obj.atWindow(P.batch_counts,wi,n,'batch_counts'); backEnabled=batch>1;
            maxB=obj.atWindow(P.max_batches,wi,n,'max_batches');
            maxT=obj.atWindow(P.max_window_seconds,wi,n,'max_window_seconds');
            record=struct(VIndex=vi,windowIndex=wi,V_meas=P.V_meas_list(vi), ...
                window=P.horizontal_windows(wi),conductanceRef=P.conductance_ref,G_ss=[], ...
                backEnabled=backEnabled,initialVBack=back,acceptedCount=0,attempts=0,recoveries=0, ...
                status='collecting',timeVector=[],meanCurrent=[],meanDeltaCurrent=[], ...
                pointCounts=[],actualWindows=[],batches=struct([]));
            slot=numel(obj.Results.windows)+1;
            if isempty(obj.Results.windows), obj.Results.windows=record;
            else, obj.Results.windows(slot)=record; end
            total=[]; delta=[]; points=[]; emptyBatches=0; needSteady=~P.response_only; scaleFloor=0;
            started=tic; seeker=[];
            if P.response_only
                if wi>1 && backEnabled
                    [back,gss,read]=obj.prepareBack(vi,gss,read,wi);
                    record.initialVBack=back;
                end
                record.G_ss=gss;
            end
            for bi=1:maxB
                if toc(started)>=maxT, break; end
                if needSteady
                    [gss,read]=obj.findSteady(wi,P.conductance_ref,vi);
                    if wi>1 && backEnabled
                        [back,gss,read]=obj.prepareBack(vi,gss,read,wi);
                        record.initialVBack=back;
                    end
                    record.G_ss(end+1)=gss; needSteady=false;
                    if backEnabled && ~P.response_only, seeker=obj.newFeedback(back); end
                end
                if toc(started)>=maxT, break; end
                count=min(batch,target-record.acceptedCount);
                obj.configureTransient(vi,wi,count,gss,read,'source',back,backEnabled);
                if scaleFloor>0
                    TP=obj.Transient.getParam();
                    obj.Transient.update_parameter(vertical_scale=max(TP.vertical_scale,scaleFloor));
                end
                planned=obj.Transient.PulseGenerator.CachedALWG.Timing.total_time;
                if toc(started)+planned>maxT, break; end
                obj.Transient.run(); obj.CaptureRun=obj.CaptureRun+1;
                R=obj.Transient.Results; PP=obj.Transient.getParam(); T=R.waveformTiming;
                q=P.toStruct(); q.TIA_gain=G.TIA_gain;
                preRise=[];
                if P.response_only, preRise=R.preRiseCurrentMatrix; end
                [ok,Q]=obj.selectFrames(R.timeVector,R.currentMatrix,gss,PP.VRead,q, ...
                    R.voltageCap,R.currentIncr*G.TIA_gain,PP.IOffset,T,preRise);
                if P.response_only
                    Q.baselineBeforeMeasCount=numel(R.preRiseTimeVector);
                    Q.baselineSampleTimes=R.preRiseTimeVector;
                end
                if isempty(total)
                    keep=true(size(R.timeVector));
                    if ~P.response_only
                        keep=R.timeVector>=T.baseline_interval(1) & ...
                            R.timeVector<record.window+(T.plateau_start-T.meas_start);
                    end
                    record.timeVector=R.timeVector(keep);
                    total=zeros(nnz(keep),1); delta=total; points=total;
                end
                source=P.response_only | R.timeVector<T.plateau_end-T.meas_start;
                [total,delta,points]=obj.accumulate(record.timeVector,R.timeVector(source), ...
                    R.currentMatrix(source,ok),Q.baselineCurrent(ok),total,delta,points);
                record.acceptedCount=record.acceptedCount+nnz(ok); record.attempts=record.attempts+count;
                record.pointCounts=points;
                if record.acceptedCount>0
                    record.meanCurrent=total./points; record.meanDeltaCurrent=delta./points;
                end
                record.actualWindows(end+1)=R.effective_window;
                Q.V_back=back; Q.G_ref=gss; Q.childRun=obj.CaptureRun;
                Q.elapsedSeconds=toc(started); Q.requestedScope=R.requestedScope;
                Q.actualScope=R.actualScope; Q.effective_window=R.effective_window;
                Q.timeAlignment=R.timeAlignment; Q.triggerSafety=R.triggerSafety;
                Q.endBaseTime=T.end_base_time;
                % currentMatrix has the SMU offset removed; reconstruct scope volts.
                volts=([preRise; R.currentMatrix]+PP.IOffset)*G.TIA_gain;
                finiteVolts=volts(isfinite(volts));
                Q.scopeVoltageMin=NaN; Q.scopeVoltageMax=NaN;
                if ~isempty(finiteVolts)
                    Q.scopeVoltageMin=min(finiteVolts); Q.scopeVoltageMax=max(finiteVolts);
                end
                Q.verticalSelection=R.verticalSelection;
                Q.scopeClipped=any(abs(finiteVolts)>=R.voltageCap-2*R.currentIncr*G.TIA_gain);
                if Q.scopeClipped
                    scaleFloor=max(scaleFloor,2*R.actualScope.vertical_scale);
                end
                Q.VRead=PP.VRead; Q.backEnabled=backEnabled;
                Q.parameterNext=back; Q.predictedSequence=[]; Q.maxLength=NaN; Q.servoDone=false;
                if backEnabled && ~P.response_only && any(Q.endValid)
                    y=(Q.G_end(Q.endValid)-gss)*PP.VRead*G.TIA_gain;
                    S=obj.getParam('PulseParamServo');
                    if ~S.all_frames, y=y(end); end
                    [next,done,~,prediction,length]=seeker.step(y(:),R.voltageCap);
                    Q.parameterNext=next; Q.predictedSequence=prediction;
                    Q.maxLength=length; Q.servoDone=done;
                    if done && seeker.Iteration>=seeker.MaxSteps, seeker.refresh_step_limit(); end
                end
                if any(ok), emptyBatches=0; else, emptyBatches=emptyBatches+1; end
                recovery='';
                if backEnabled && ~P.response_only
                    tolerance=max(P.recovery_tolerance_abs,P.recovery_tolerance_rel*abs(gss));
                    S=obj.getParam('PulseParamServo');
                    atBound=abs(back-S.lower_bound)<1e-6 || abs(back-S.upper_bound)<1e-6;
                    if atBound, tolerance=min(tolerance,Q.tolerance); end
                    if ~Q.endValid(end), recovery='end_invalid';
                    elseif abs(Q.G_end(end)-gss)>tolerance, recovery='end_conductance';
                    end
                end
                if isempty(recovery) && emptyBatches>=P.recover_after_empty, recovery='empty_batches'; end
                Q.recoveryReason=recovery;
                R.set(accepted=ok,frameQuality=Q,conductanceRef=P.conductance_ref,G_ref=gss);
                if isempty(record.batches), record.batches=Q; else, record.batches(end+1)=Q; end
                obj.Results.windows(slot)=record;
                obj.pushParamSnapshot(); obj.saveData(); obj.updateMonitor();
                if record.acceptedCount>=target, record.status='complete'; break; end
                back=Q.parameterNext;
                if ~isempty(recovery)
                    if P.response_only || record.recoveries>=P.max_recoveries, break; end
                    record.recoveries=record.recoveries+1; needSteady=true; emptyBatches=0;
                elseif ~backEnabled && ~P.response_only
                    needSteady=true;
                end
            end
            if ~strcmp(record.status,'complete'), record.status='limit_reached'; end
            obj.Results.windows(slot)=record;
        end

        function [gss,read]=findSteady(obj,wi,ref,vi)
            P=obj.getParam();
            deadline=Utils.measurementCheckpoint(0,P.steady_max_seconds); %#ok<NASGU>
            batch=obj.atWindow(P.batch_counts,wi,numel(P.horizontal_windows),'batch_counts');
            obj.configureStages(vi,wi,1,obj.initialBack(P.V_meas_list(vi)),batch>1);
            obj.Steady.update_parameter(conductance_ref=ref,target_length=P.steady_min_length, ...
                min_vertical_scale=P.min_vertical_scale,is_resetting=true);
            for k=1:P.steady_attempts
                obj.Steady.run(); R=obj.Steady.Results;
                if isfinite(R.conductance) && R.conductance>0 && R.maxLength>=P.steady_min_length && ...
                        (~isprop(R,'converged') || R.converged)
                    gss=R.conductance; SP=obj.Steady.getParam(); read=SP.VRead; return;
                end
            end
            error('RetentionAdaptive:SteadyState','No stable positive conductance established.');
        end

        function configureTransient(obj,vi,wi,count,gss,read,mode,back,enabled)
            P=obj.getParam(); win=P.horizontal_windows(wi);
            rate=P.target_record_length/win;
            peak=NaN; referenceWindow=NaN; scale=obj.InitialVerticalScale;
            if strcmp(mode,'source') && wi>1
                W=obj.Results.windows;
                prior=W([W.VIndex]==vi & [W.windowIndex]==wi-1);
                assert(isscalar(prior) && ~isempty(prior.batches), ...
                    'RetentionAdaptive:VerticalReference','Previous source window has no range evidence.');
                B=prior.batches;
                peaks=max(abs([B.scopeVoltageMin]),abs([B.scopeVoltageMax]));
                widths=[B.effective_window];
                score=peaks;
                if ~P.response_only, score=peaks./widths; end
                score(~isfinite(score) | ~isfinite(widths) | widths<=0)=-Inf;
                [best,index]=max(score);
                assert(isfinite(best),'RetentionAdaptive:VerticalReference','No finite previous-window voltage extrema.');
                peak=peaks(index); referenceWindow=widths(index);
                scale=peak/2;
            end
            if abs(gss*read)>=1e-4, read=sign(read)*.9e-4/gss; end
            obj.Transient.update_parameter(mode=mode,conductance=gss,VRead=read, ...
                FastFrame_count=count,all_frames=true,sample_rate=rate, ...
                vertical_scale=max(P.min_vertical_scale,scale),min_vertical_scale=P.min_vertical_scale, ...
                vertical_reference_peak=peak, ...
                vertical_reference_window=referenceWindow, ...
                min_baseline_points=P.min_baseline_points,baseline_estimator=P.baseline_estimator, ...
                baseline_guard=P.baseline_guard,response_only=P.response_only,skip_init_shutdown=false, ...
                response_prerise_points=P.response_prerise_points, ...
                rearm_record_fraction=.5+.5*(P.response_only && wi>1));
            obj.configureStages(vi,wi,count,back,enabled);
        end

        function configureStages(obj,vi,wi,count,back,enabled)
            P=obj.getParam(); F=obj.Steady.getParam(); S=obj.Servo.getParam();
            fc=obj.conditioningRepeat(P,wi,F.FastFrame_count);
            sc=obj.conditioningRepeat(P,wi,S.FastFrame_count);
            cfg=obj.windowPulse(P,obj.PulseTemplate,vi,wi,count,back,enabled);
            generators={obj.Transient.PulseGenerator,obj.Steady.PulseGenerator,obj.Servo.PulseGenerator};
            copies={cfg,cfg,cfg}; copies{2}.skip_meas=true;
            copies{2}.repeat=fc; copies{3}.repeat=sc;
            % A terminal no-back window has no executable back servo. Keep its
            % dormant generator valid as one shot; never repeat that plateau.
            if ~enabled, copies{3}.repeat=1; end
            for k=1:numel(generators)
                names=fieldnames(copies{k}); values=struct2cell(copies{k});
                args=reshape([names.';values.'],1,[]);
                generators{k}.update_parameter(args{:});
            end
            obj.Steady.update_parameter(FastFrame_count=fc);
            obj.Servo.update_parameter(FastFrame_count=sc);
        end

        function [back,gss,read]=prepareBack(obj,vi,gss,read,wi)
            % Full original mode/controller, bounded continuation as in legacy retention.
            P=obj.getParam(); S=obj.Servo.getParam();
            batch=obj.atWindow(P.batch_counts,wi,numel(P.horizontal_windows),'batch_counts');
            required=max(S.target_length,batch);
            obj.Servo.Transient.update_parameter(min_vertical_scale=P.min_vertical_scale, ...
                response_only=false,fixed_meas_width=P.response_only, ...
                rearm_record_fraction=.5+.5*(P.response_only && wi>1));
            obj.Servo.update_parameter(conductance=gss,VRead=read,field_name='V_back', ...
                vertical_scale=max(S.vertical_scale,P.min_vertical_scale), ...
                sample_rate=max(1.5625,P.target_record_length/P.horizontal_windows(wi)), ...
                start_point=obj.initialBack(P.V_meas_list(vi)),target_length=required,is_resetting=false,stop_at_bound=true);
            obj.configureStages(vi,wi,batch,obj.initialBack(P.V_meas_list(vi)),true);
            entry=struct(VIndex=vi,V_meas=P.V_meas_list(vi),windowIndex=wi,window=P.horizontal_windows(wi), ...
                G_ss=gss,requiredLength=required,V_back=NaN,complete=false,runs={{}},recoveries=struct([]));
            slot=numel(obj.Results.preparation)+1;
            if isempty(obj.Results.preparation), obj.Results.preparation=entry;
            else, obj.Results.preparation(slot)=entry; end
            obj.Servo.initialize_BBZS();
            for attempt=1:5
                obj.Servo.run(); R=obj.Servo.Results;
                run=R.toStruct(); run.G_ss_used=gss; run.VRead_used=read;
                entry.runs{end+1}=run; entry.V_back=R.paramTarget;
                entry.complete=isfinite(R.paramTarget) && R.paramTarget>=S.lower_bound && ...
                    R.paramTarget<=S.upper_bound && R.maxLength>=required && ...
                    (~isprop(R,'converged') || R.converged);
                obj.Results.preparation(slot)=entry; obj.saveData();
                if entry.complete, back=R.paramTarget; return; end
                status=struct(converged=false);
                if attempt<5 && TestModes.PulseParamServo.needsSteadyRefresh(S,R.paramTarget,status)
                    recovery=struct(afterAttempt=attempt,reason='bound_unconverged', ...
                        V_back=R.paramTarget,previousGss=gss,commonReference=P.conductance_ref, ...
                        G_ss=NaN,VRead=NaN,complete=false,steadyResult=struct());
                    if isempty(entry.recoveries), entry.recoveries=recovery;
                    else, entry.recoveries(end+1)=recovery; end
                    obj.Results.preparation(slot)=entry; obj.saveData();
                    fprintf('Back servo at bound without convergence: refreshing local G_ss.\n');
                    [gss,read]=obj.findSteady(wi,P.conductance_ref,vi);
                    obj.configureStages(vi,wi,batch,obj.initialBack(P.V_meas_list(vi)),true);
                    recovery.G_ss=gss; recovery.VRead=read; recovery.complete=true;
                    recovery.steadyResult=obj.Steady.Results.toStruct();
                    entry.recoveries(end)=recovery; entry.G_ss=gss;
                    obj.Results.preparation(slot)=entry; obj.saveData();
                    obj.Servo.update_parameter(conductance=gss,VRead=read, ...
                        start_point=obj.initialBack(P.V_meas_list(vi)));
                    obj.Servo.initialize_BBZS();
                end
            end
            error('RetentionAdaptive:Servo','Window %g s V_back servo did not reach required stable length.',P.horizontal_windows(wi));
        end

        function back=initialBack(obj,voltage)
            P=obj.getParam(); S=obj.getParam('PulseParamServo'); back=obj.InitialBackStart;
            if isnan(back), back=P.V_base-voltage+P.V_meas_diff*sign(voltage); end
            back=max(S.lower_bound,min(S.upper_bound,back));
        end

        function seeker=newFeedback(obj,start)
            S=obj.getParam('PulseParamServo'); cfg=S.toStruct(); cfg.start_point=start;
            seeker=TestModes.PulseParamServo.createFeedback(cfg);
        end

        function gate=collectGate(obj,vi,back,gss,read)
            P=obj.getParam(); n=numel(P.horizontal_windows);
            batch=obj.atWindow(P.batch_counts,1,n,'batch_counts'); enabled=batch>1;
            remaining=P.gate_count; total=[]; delta=[]; points=[]; grid=[]; groups={};
            while remaining>0
                if ~P.response_only && (isempty(groups) || ~enabled)
                    [gss,read]=obj.findSteady(1,P.conductance_ref,vi);
                end
                count=min(batch,remaining);
                obj.configureTransient(vi,1,count,gss,read,'gate',back,enabled);
                obj.Transient.run(); obj.CaptureRun=obj.CaptureRun+1; R=obj.Transient.Results;
                keep=true(size(R.timeVector));
                if ~P.response_only
                    keep=R.timeVector>=0 & R.timeVector<P.horizontal_windows(1)+ ...
                        R.waveformTiming.plateau_start-R.waveformTiming.meas_start;
                end
                if isempty(grid)
                    grid=R.timeVector(keep); total=zeros(size(grid)); delta=total; points=total;
                end
                source=P.response_only | R.timeVector<R.waveformTiming.plateau_end-R.waveformTiming.meas_start;
                [total,delta,points]=obj.accumulate(grid,R.timeVector(source), ...
                    R.currentMatrix(source,:),zeros(1,count),total,delta,points);
                groups{end+1}=struct(childRun=obj.CaptureRun,requestedScope=R.requestedScope, ...
                    actualScope=R.actualScope,effective_window=R.effective_window, ...
                    verticalSelection=R.verticalSelection,timeAlignment=R.timeAlignment, ...
                    triggerSafety=R.triggerSafety); %#ok<AGROW>
                remaining=remaining-count; obj.saveData();
            end
            gate=struct(VIndex=vi,V_meas=P.V_meas_list(vi),window=P.horizontal_windows(1),V_back=back, ...
                timeVector=grid,meanCurrent=total./points,pointCounts=points,count=P.gate_count,captures={groups});
        end

        function combined=combineWindows(obj)
            P=obj.getParam(); W=obj.Results.windows; combined=struct([]);
            for vi=1:numel(P.V_meas_list)
                t=[]; y=[]; origin=[]; counts=[];
                for k=find([W.VIndex]==vi)
                    if W(k).acceptedCount==0, continue; end
                    keep=W(k).timeVector>=0 & isfinite(W(k).meanDeltaCurrent);
                    if ~isempty(t), keep=keep & W(k).timeVector>t(end); end
                    t=[t;W(k).timeVector(keep)]; y=[y;W(k).meanDeltaCurrent(keep)]; %#ok<AGROW>
                    counts=[counts;W(k).pointCounts(keep)]; %#ok<AGROW>
                    origin=[origin;repmat(W(k).windowIndex,nnz(keep),1)]; %#ok<AGROW>
                end
                entry=struct(V_meas=P.V_meas_list(vi),timeVector=t,meanDeltaCurrent=y, ...
                    windowIndex=origin,pointCounts=counts);
                if isempty(combined), combined=entry; else, combined(end+1)=entry; end %#ok<AGROW>
            end
        end

        function validateConfig(obj,P)
            assert(isa(obj.Transient.PulseGenerator,'TestModes.PulseTrainDescVBlock') && ...
                isa(obj.Steady.PulseGenerator,'TestModes.PulseTrainDescVBlock') && ...
                isa(obj.Servo.PulseGenerator,'TestModes.PulseTrainDescVBlock'), ...
                'RetentionAdaptive:Generator','Steady, servo and transient children must use PulseTrainDescVBlock.');
            for key={'warmup_counts','baseline_time','long_window_threshold','feedback_gain', ...
                    'feedback_max_step','back_bounds','V_back_start','max_attempts'}
                assert(~isprop(P,key{1}),'RetentionAdaptive:RemovedParameter', ...
                    'Removed %s: use block_counts/base_time/batch_counts and PulseParamServo settings.',key{1});
            end
            validateattributes(P.horizontal_windows,{'numeric'},{'vector','finite','positive','increasing'});
            validateattributes(P.V_meas_list,{'numeric'},{'vector','real','finite','nonempty'});
            validateattributes(P.base_time,{'numeric'},{'scalar','real','finite','positive'});
            validateattributes(P.baseline_guard,{'numeric'},{'scalar','real','finite','nonnegative'});
            validateattributes(P.target_record_length,{'numeric'},{'scalar','real','finite','positive'});
            validateattributes(P.min_vertical_scale,{'numeric'},{'scalar','real','finite','positive'});
            for key={'target_counts','batch_counts','block_counts','max_batches','max_window_seconds'}
                for wi=1:numel(P.horizontal_windows)
                    v=obj.atWindow(P.(key{1}),wi,numel(P.horizontal_windows),key{1});
                    validateattributes(v,{'numeric'},{'scalar','real','finite','positive'});
                    if ~strcmp(key{1},'max_window_seconds')
                        assert(v==fix(v),'RetentionAdaptive:Count','Counts must be integers.');
                    end
                end
            end
            validateattributes(P.check_minimum_time_budget,{'logical','numeric'},{'scalar','binary'});
            F=obj.Steady.getParam(); S=obj.Servo.getParam();
            for wi=1:numel(P.horizontal_windows)
                obj.steadyBlocks(P,wi);
                obj.conditioningRepeat(P,wi,F.FastFrame_count);
                obj.conditioningRepeat(P,wi,S.FastFrame_count);
            end
            if P.check_minimum_time_budget
                F=obj.Steady.getParam(); B=obj.Transient.PulseGenerator.getParam();
                minimum=TestModes.RetentionAdaptive.minimumWindowSeconds(P.toStruct(),F.toStruct(),B.toStruct());
                for wi=1:numel(minimum)
                    budget=obj.atWindow(P.max_window_seconds,wi,numel(minimum),'max_window_seconds');
                    assert(budget>minimum(wi),'RetentionAdaptive:TimeBudget', ...
                        'Window%g s budget%g s cannot fit even minimum preparation+one batch%g s (IO/arming extra).', ...
                        P.horizontal_windows(wi),budget,minimum(wi));
                end
            end
            for key={'conductance_tolerance_rel','conductance_tolerance_abs', ...
                    'baseline_std_max','baseline_drift_max','recovery_tolerance_rel','recovery_tolerance_abs'}
                validateattributes(P.(key{1}),{'numeric'},{'scalar','real','finite','nonnegative'});
            end
            validateattributes(P.min_baseline_points,{'numeric'},{'scalar','integer','positive'});
            assert(any(strcmp(P.baseline_estimator,{'leading','time_bins'})), ...
                'RetentionAdaptive:BaselineEstimator','Unknown baseline_estimator.');
            validateattributes(P.gate_count,{'numeric'},{'scalar','integer','nonnegative'});
            validateattributes(P.steady_max_seconds,{'numeric'},{'scalar','real','finite','positive'});
            validateattributes(P.steady_attempts,{'numeric'},{'scalar','integer','positive'});
            validateattributes(P.max_recoveries,{'numeric'},{'scalar','integer','nonnegative'});
            validateattributes(P.recover_after_empty,{'numeric'},{'scalar','integer','positive'});
            S=obj.getParam('PulseParamServo');
            assert(isfinite(S.lower_bound) && isfinite(S.upper_bound) && S.lower_bound<S.upper_bound, ...
                'RetentionAdaptive:Bounds','Invalid original servo bounds.');
            assert(isnumeric(S.feedback_gain) && isscalar(S.feedback_gain) && isreal(S.feedback_gain) && ...
                isfinite(S.feedback_gain) && S.feedback_gain~=0, ...
                'PulseParamServo:FeedbackGain','feedback_gain must be a finite nonzero real scalar.');
        end

        function stopHardware(obj)
            try
                obj.Scope.stop();
            catch
            end
            try
                obj.B1500.shutdown();
            catch
            end
            [~,G]=obj.getParam();
            try
                obj.B1500.smooth_zero(20,[G.Offset_channel G.D]);
            catch
            end
            try
                obj.B1500.shutdown(true);
            catch
            end
        end
    end
    methods (Static)
        function plotResults(ax,R)
            if ~isfield(R,'windows'), return; end
            hasGate=isfield(R,'gate') && ~isempty(R.gate);
            if hasGate, yyaxis(ax,'left'); end
            hold(ax,'on'); colors=lines(max(1,numel(R.windows)));
            displayMin=Inf; displayMax=0;
            for k=1:numel(R.windows)
                W=R.windows(k); if isempty(W.meanDeltaCurrent), continue; end
                keep=find(W.timeVector>0 & isfinite(W.meanDeltaCurrent));
                if isempty(keep), continue; end
                keep=keep(unique(round(linspace(1,numel(keep),min(5000,numel(keep))))));
                displayMin=min(displayMin,min(W.timeVector(keep))); displayMax=max(displayMax,max(W.timeVector(keep)));
                semilogx(ax,W.timeVector(keep),W.meanDeltaCurrent(keep)*1e9, ...
                    'LineStyle','-','Marker','none','LineWidth',1.3,'Color',colors(k,:),'Tag','source','DisplayName', ...
                    sprintf('Source %.3g V | request %.3g s, actual %.3g-%.3g s | N=%d (%s)', ...
                    W.V_meas,W.window,min(W.actualWindows),max(W.actualWindows),W.acceptedCount,W.status));
            end
            ylabel(ax,'Source current change (nA)','Interpreter','none'); ax.YColor=[.15 .15 .15];
            if hasGate
                yyaxis(ax,'right'); hold(ax,'on');
                for k=1:numel(R.gate)
                    Q=R.gate(k); keep=find(Q.timeVector>0 & isfinite(Q.meanCurrent));
                    if isempty(keep), continue; end
                    keep=keep(unique(round(linspace(1,numel(keep),min(5000,numel(keep))))));
                    displayMin=min(displayMin,min(Q.timeVector(keep))); displayMax=max(displayMax,max(Q.timeVector(keep)));
                    semilogx(ax,Q.timeVector(keep),Q.meanCurrent(keep)*1e9, ...
                        '--','Marker','none','Color',[.3 .3 .3],'LineWidth',1.2,'Tag','gate', ...
                        'DisplayName',sprintf('Gate %.3g V | N=%d',Q.V_meas,Q.count));
                end
                ylabel(ax,'Gate current (nA)','Interpreter','none'); ax.YColor=[.3 .3 .3]; hold(ax,'off');
            end
            if hasGate, yyaxis(ax,'left'); end
            set(ax,'XScale','log','XMinorGrid','off','YMinorGrid','off');
            if isfinite(displayMin) && displayMax>displayMin, xlim(ax,[displayMin displayMax]); end
            xlabel(ax,'Time from programmed gate rise (s)','Interpreter','none');
            if isfield(R,'conductanceRef')
                title(ax,sprintf('Retention | initial reference %.4g mS',R.conductanceRef*1e3),'Interpreter','none');
            else
                title(ax,'Retention','Interpreter','none');
            end
            if isfield(R,'complete')
                status='INCOMPLETE'; if R.complete, status='COMPLETE'; end
                title(ax,sprintf('%s | %s',char(ax.Title.String),status),'Interpreter','none');
            end
            legend(ax,'show','Location','best','Interpreter','none'); grid(ax,'on'); hold(ax,'off');
        end
    end
end
