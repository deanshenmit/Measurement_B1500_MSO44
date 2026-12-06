classdef PulseTrainDescVBlock < TestModes.PulseGenerator
    % Descending conditioning blocks followed by a continuous, optionally hours-long meas pulse.
    %{
    PROTOCOL (seconds, volts, integer counts)
      Each shot: descending block repeated block_repeat times -> base_time
      at V_rest -> meas rise -> continuous meas_t_pulse plateau.
      back_enabled=true: fall -> ONE V_back pulse -> end_base_time at V_rest
      (end-conductance diagnostic). back_enabled=false: stop after plateau,
      without an encoded fall/back; only repeat=1 is permitted. Cleanup still
      returns output to the instrument initial value; no indefinite hold-last.
      No pre pulse, warmup/conditioning distinction, or inter-block rest.
      base_time sets the pre-meas wait; end_base_time=NaN follows base_time
      when compiled standalone. SampleTransient automatically lengthens the
      end dwell for sufficient post-back samples at the actual scope rate,
      without changing back_t_pulse. capture_margin is automatic acquisition
      padding, not a conditioning wait. For repeated captures SampleTransient
      may extend it at V_rest so the next trigger follows the delayed record
      end by at least1/2 record durations plus read-back holdoff and extra
      rearm margin (SampleTransient default1ms). It is outside the acquired tail.
      Trigger is at sequence start; delayed acquisition samples the pre-meas base interval and the complete response.

    INPUTS .self
      desc_V_up_start=2.8, desc_V_dn_start=-3.2, V_rest=NaN (midpoint).
      desc_V_step=.2; desc_t_pulse=10us; desc_t_edge=10us;
      desc_t_period=100us; desc_t_delay=50us; block_repeat=1.
      base_time=5ms; V_meas=-.2; meas_t_pulse=35ms (plateau, excludes edges).
      end_base_time=NaN (defaults to base_time; acquisition owns adaptive value).
      back_enabled=true; V_back=1.87; back_t_pulse=10us; t_edge=10us.
      skip_meas=false (true for FSS); repeat=1; trigger_state=1 (or 0).
      loadZ=1e6 ohm; execution_timeout_margin=30s; capture_margin=10us.
      RetentionAdaptive owns counts, voltage endpoints and back_enabled per
      window. Removed old keys are rejected with migration instructions.

    OUTPUT / OFFLINE compile(struct)
      CachedALWG holds encoded bytes plus Patterns, Sequence and Timing.
      Timing positions are relative to sequence start, except baseline_interval
      and tail_interval, which are relative to meas rise. capture_end excludes
      automatic padding. No fixed waveform/sample-array length is assumed.
      Voltage quantization 1mV, timing 10ns. ALWG limits: <=512 patterns/entries,
      sum(vectors)+patterns<=1024, vector<=671.088630ms, entry count<=1048576.
      Plateau is repeated constant data, never repeated trapezoid edges;
      50ns inter-index setup delays are accounted for in the plateau width.
      global.gateSafetyEnabled validates actual serialized bytes before output,
      requires below-threshold endpoints, and inserts1ms between separate runs.
    %}
    properties (SetAccess = private)
        CachedALWG
    end
    methods (Static)
        function defaults = default_param_list()
            defaults.self = struct(loadZ=1e6, mode='ALWG', ...
                desc_V_up_start=2.5, desc_V_dn_start=-2.5, V_rest=NaN, ...
                desc_V_step=.1, desc_t_pulse=10e-6, desc_t_edge=10e-6, ...
                desc_t_period=100e-6, desc_t_delay=50e-6, block_repeat=1, ...
                base_time=5e-3, end_base_time=NaN, skip_meas=false, V_meas=-.2, ...
                meas_t_pulse=35e-3, V_back=0, back_enabled=true, ...
                back_t_pulse=10e-6, t_edge=10e-6, capture_margin=10e-6, ...
                trigger_state=1, repeat=1, execution_timeout_margin=30);
        end

        function C = compile(P)
            removed={'desc_repeat','warmup_repeat','conditioning_rest','baseline_time', ...
                'V_pre','no_pre','t_pre','no_back','t_back','t_pulse','rearm_time'};
            for k=1:numel(removed)
                assert(~isfield(P,removed{k}),'PulseTrainDescVBlock:RemovedParameter', ...
                    'Removed parameter %s: use block_repeat, base_time, back_enabled and back_t_pulse.',removed{k});
            end
            D = TestModes.PulseTrainDescVBlock.default_param_list();
            names = fieldnames(D.self);
            for k = 1:numel(names)
                if ~isfield(P,names{k}), P.(names{k}) = D.self.(names{k}); end
            end
            countNames = {'block_repeat','repeat'};
            for k=1:numel(countNames)
                validateattributes(P.(countNames{k}),{'numeric'}, ...
                    {'scalar','real','finite','integer','nonnegative'},'',countNames{k});
            end
            assert(P.block_repeat>=1 && P.repeat>=1 && P.repeat<=1e6, ...
                'PulseTrainDescVBlock:Count','block_repeat >=1; repeat must be 1..1e6.');
            assert(ismember(P.trigger_state,[0 1]),'PulseTrainDescVBlock:Trigger', ...
                'Use trigger_state=1 (sequence start) or 0 (disabled).');
            if isnan(P.end_base_time), P.end_base_time=P.base_time; end
            timeNames = {'desc_t_pulse','desc_t_edge','desc_t_period', ...
                'desc_t_delay','meas_t_pulse','back_t_pulse','t_edge','base_time','end_base_time','capture_margin'};
            for k=1:numel(timeNames)
                validateattributes(P.(timeNames{k}),{'numeric'}, ...
                    {'scalar','real','finite','nonnegative'},'',timeNames{k});
            end
            assert(P.desc_t_edge>=1e-8 && P.t_edge>=1e-8 && ...
                P.desc_t_pulse>=1e-8 && P.back_t_pulse>=1e-8 && P.meas_t_pulse>=1e-8, ...
                'PulseTrainDescVBlock:Timing','Edges and plateaus must be >=10ns.');
            validateattributes(P.desc_V_step,{'numeric'},{'scalar','real','finite','positive'});
            validateattributes(P.execution_timeout_margin,{'numeric'},{'scalar','real','finite','positive'});
            validateattributes(P.loadZ,{'numeric'},{'scalar','real','finite','>=',.1,'<=',1e6});
            if isnan(P.V_rest), P.V_rest=(P.desc_V_up_start+P.desc_V_dn_start)/2; end
            validateattributes(P.back_enabled,{'logical','numeric'},{'scalar','binary'});
            assert(P.skip_meas || P.back_enabled || P.repeat==1, ...
                'PulseTrainDescVBlock:TerminalRepeat','No-back terminal waveform must run as one shot.');
            voltages=[P.V_rest P.V_meas P.V_back P.desc_V_up_start P.desc_V_dn_start];
            validateattributes(voltages,{'numeric'},{'real','finite','>=',-40,'<=',40});
            span=abs(P.desc_V_up_start-P.desc_V_dn_start);
            assert(span>0 && P.V_rest>=min(P.desc_V_up_start,P.desc_V_dn_start) && ...
                P.V_rest<=max(P.desc_V_up_start,P.desc_V_dn_start), ...
                'PulseTrainDescVBlock:Descent','V_rest must lie between distinct starting voltages.');
            base=round(P.V_rest*1e3)/1e3;
            patterns=struct('initial',{},'vectors',{}); seq=zeros(0,2);
            clockTicks=0; previous=-1; quantum=1e-8; switchTicks=5;
            % First/last entry share this index: no extra inter-sequence setup.
            guard=addPattern(base,[base 1000]); % 10us
            addStep(guard,1);
            pairs=ceil(span/(2*P.desc_V_step));
            assert(pairs<=100,'PulseTrainDescVBlock:Capacity', ...
                'Descending block exceeds vector memory; increase desc_V_step.');
            v=zeros(0,2);
            for k=0:pairs-1
                f=1-k*2*P.desc_V_step/span;
                peaks=base+([P.desc_V_up_start P.desc_V_dn_start]-base)*f;
                for peak=peaks
                    v=[v; trapezoid(peak,P.desc_t_pulse,P.desc_t_edge, ...
                        P.desc_t_delay,P.desc_t_period)]; %#ok<AGROW>
                end
            end
            desc=addPattern(base,v);
            addStep(desc,P.block_repeat);
            addHold(base,P.base_time);
            T=struct(meas_start=NaN,plateau_start=NaN,plateau_end=NaN, ...
                capture_start=NaN,capture_end=NaN,baseline_interval=[NaN NaN], ...
                tail_interval=[NaN NaN],back_enabled=logical(P.back_enabled),end_base_time=0);
            if ~P.skip_meas
                rise=addPattern(base,[P.V_meas ticks(P.t_edge)]);
                riseStart=(clockTicks+switchTicks)*quantum;
                addStep(rise,1);
                plateauStart=clockTicks*quantum;
                holdTicks=ticks(P.meas_t_pulse)-switchTicks*(1+logical(P.back_enabled));
                assert(holdTicks>=1,'PulseTrainDescVBlock:Timing', ...
                    'Meas plateau must exceed pattern setup overhead.');
                addHold(P.V_meas,holdTicks*quantum);
                plateauEnd=(clockTicks+switchTicks*logical(P.back_enabled))*quantum;
                T.meas_start=riseStart; T.plateau_start=plateauStart;
                T.plateau_end=plateauEnd;
                T.baseline_interval=[-ticks(P.base_time)*quantum 0];
                T.capture_start=riseStart-ticks(P.base_time)*quantum;
                if P.back_enabled
                    fall=addPattern(P.V_meas,[base ticks(P.t_edge)]);
                    addStep(fall,1);
                    back=addPattern(base,trapezoid(P.V_back,P.back_t_pulse,P.t_edge,0, ...
                        P.back_t_pulse+2*P.t_edge));
                    addStep(back,1);
                    addHold(base,P.end_base_time);
                    T.end_base_time=ticks(P.end_base_time)*quantum;
                    T.tail_interval=[clockTicks*quantum-T.end_base_time clockTicks*quantum]-riseStart;
                    T.capture_end=clockTicks*quantum;
                    addHold(base,P.capture_margin);
                    addStep(guard,1);
                else
                    T.capture_end=plateauEnd;
                    addHold(P.V_meas,P.capture_margin);
                end
            else
                addStep(guard,1);
            end
            assert(numel(patterns)<=512 && size(seq,1)<=512 && ...
                sum(arrayfun(@(p)size(p.vectors,1),patterns))+numel(patterns)<=1024, ...
                'PulseTrainDescVBlock:Capacity','ALWG pattern/vector/sequence memory exceeded.');
            T.sequence_time=clockTicks*quantum; T.total_time=T.sequence_time*P.repeat;
            T.meas_t_pulse=T.plateau_end-T.plateau_start;
            C=struct(Patterns=patterns,Sequence=seq,Timing=T);
            C.pattern_binary=TestModes.PulseTrainDescVBlock.encodePatterns(patterns);
            C.sequence_binary=TestModes.PulseTrainDescVBlock.encodeSequence(seq);
            C.pattern_bytes=numel(C.pattern_binary); C.sequence_bytes=numel(C.sequence_binary);

            function t=ticks(s)
                t=round(s/quantum);
            end
            function w=trapezoid(peak,width,edge,delay,period)
                active=ticks(delay)+2*ticks(edge)+ticks(width);
                tail=ticks(period)-active;
                assert(tail>=0,'PulseTrainDescVBlock:Period','Pulse period is shorter than its active segments.');
                w=[base ticks(delay); peak ticks(edge); peak ticks(width); ...
                    base ticks(edge); base tail];
                w=w(w(:,2)>0,:);
            end
            function index=addPattern(initial,w)
                assert(~isempty(w) && all(w(:,2)>=1 & w(:,2)<=67108863), ...
                    'PulseTrainDescVBlock:Vector','Vector times must be 10ns..671.088630ms.');
                assert(size(w,1)<=1023,'PulseTrainDescVBlock:Capacity','Pattern exceeds vector memory.');
                w(:,1)=round(w(:,1)*1e3)/1e3;
                index=numel(patterns); % ALWG indices are zero-based.
                patterns(end+1)=struct(initial=round(initial*1e3)/1e3,vectors=w);
            end
            function addStep(index,count)
                while count>0
                    part=min(count,1048576);
                    if previous~=index && previous~=-1, clockTicks=clockTicks+switchTicks; end
                    seq(end+1,:)=[index part]; %#ok<AGROW>
                    clockTicks=clockTicks+sum(patterns(index+1).vectors(:,2))*part;
                    previous=index; count=count-part;
                    assert(size(seq,1)<=512,'PulseTrainDescVBlock:Capacity','Too many sequence entries.');
                end
            end
            function addHold(level,s)
                n=ticks(s);
                if n<=0, return; end
                % Quantized constant patterns, not trapezoid repetition.
                chunk=1e6; % 10ms
                count=floor(n/chunk); remainder=mod(n,chunk);
                if count>0
                    if remainder>0
                        % Different residual index inserts another 50ns.
                        if remainder<=switchTicks
                            count=count-1; remainder=remainder+chunk;
                        end
                        if count>0, remainder=remainder-switchTicks; end
                    end
                    if count>0, addStep(addPattern(level,[level chunk]),count); end
                end
                if remainder>0, addStep(addPattern(level,[level remainder]),1); end
            end
        end
    end
    methods
        function obj=PulseTrainDescVBlock(varargin)
            obj@TestModes.PulseGenerator(varargin{:});
            obj.rebuild();
        end
        function update_parameter(obj,varargin)
            update_parameter@TestModes.PulseGenerator(obj,varargin{:});
            obj.rebuild();
        end
        function pattern(obj)
            P=obj.getParam(); C=obj.CachedALWG;
            obj.B1500.write(sprintf('SPRM 1,%d',P.repeat));
            obj.B1500.write(sprintf('ALW 1,%d',C.pattern_bytes));
            obj.B1500.writeBinary(C.pattern_binary);
            obj.B1500.write(sprintf('ALS %d',C.sequence_bytes));
            obj.B1500.writeBinary(C.sequence_binary);
        end
    end
    methods (Access=protected)
        function runExp(obj)
            [P,G]=obj.getParam();
            if Utils.GateSafety.enabled(G)
                obj.CachedALWG.gateSafety=Utils.GateSafety.alwg(obj.CachedALWG);
                pause(1e-3); % Previous run ended below threshold; isolate bursts.
            end
            cleanup=onCleanup(@()obj.stopOutput());
            obj.B1500.initialize_SPGU(P.toStruct());
            obj.pattern();
            obj.B1500.write('CN 1'); obj.B1500.write('SPUPD 1');
            obj.B1500.write(sprintf('STGP 1,%d',P.trigger_state));
            obj.B1500.checkCommandErrors(obj.B1500.query('ERRX?'));
            Utils.measurementCheckpoint(obj.CachedALWG.Timing.total_time+5);
            obj.B1500.write('SRP');
            started=tic;
            deadline=obj.CachedALWG.Timing.total_time+P.execution_timeout_margin;
            while true
                Utils.measurementCheckpoint();
                status=strtrim(obj.B1500.query('SPST?'));
                assert(~isempty(status) && ismember(status(1),'01'), ...
                    'PulseTrainDescVBlock:Status','Invalid SPST? response.');
                if status(1)=='0', break; end
                if toc(started)>deadline
                    error('PulseTrainDescVBlock:Timeout','SPGU exceeded the compiled run duration.');
                end
                pause(.1);
            end
            obj.B1500.checkCommandErrors(obj.B1500.query('ERRX?'));
        end
    end
    methods (Access=private)
        function stopOutput(obj)
            try
                obj.B1500.shutdown();
            catch
            end
        end
        function rebuild(obj)
            P=obj.getParam(); P.set(mode='ALWG');
            obj.CachedALWG=TestModes.PulseTrainDescVBlock.compile(P.toStruct());
        end
    end
    methods (Static, Access=private)
        function b=word(x,n)
            b=uint8(bitand(bitshift(uint64(x),-8*(n-1:-1:0)),255));
        end
        function b=voltage(v)
            u=typecast(int32(round(v*1e6)),'uint32');
            b=TestModes.PulseTrainDescVBlock.word(u,4);
        end
        function b=encodePatterns(patterns)
            W=@TestModes.PulseTrainDescVBlock.word;
            V=@TestModes.PulseTrainDescVBlock.voltage;
            b=[uint8([0 0]) W(numel(patterns),2) zeros(1,16,'uint8')];
            for k=1:numel(patterns)
                p=patterns(k); b=[b W(size(p.vectors,1),2) V(p.initial)]; %#ok<AGROW>
                for j=1:size(p.vectors,1)
                    b=[b V(p.vectors(j,1)) W(2^31+p.vectors(j,2)*10,4)]; %#ok<AGROW>
                end
            end
        end
        function b=encodeSequence(seq)
            W=@TestModes.PulseTrainDescVBlock.word;
            b=[uint8([0 0]) W(size(seq,1),2) zeros(1,16,'uint8')];
            for k=1:size(seq,1), b=[b W(seq(k,1),2) W(seq(k,2),4)]; end %#ok<AGROW>
        end
    end
end
