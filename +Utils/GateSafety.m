classdef GateSafety
    % Validate programmed gate voltages and sliding-window exposure before output.
    %{
    Opt-in global gateSafetyEnabled=true is used by the reviewed main_exp.
    Limits are |Vgate|<=2.5V and <=200us at |Vgate|>=0.5V in ANY 1ms
    sliding window (both polarities, conservatively). DC at/above threshold
    is rejected. PG uses a conservative full-edge exposure bound and requires
    >=1ms periods. Callers insert >=1ms at zero between independent bursts.

    alwg(C) independently decodes serialized bytes, resolves threshold crossings
    on every linear segment, and checks the worst periodic sliding window,
    including outer sequence wrap. This conservative periodic bound also covers
    a single finite shot. Initial/final levels must stay below threshold.
    No sampled-grid approximation; constant long holds remain compact.
    Reports describe programmed voltages, not measured overshoot/load response.
    These checks cover block ALWG, PulseOnce and DC gate reads/searches only;
    they are not a universal interlock for arbitrary modes/driver writes.
    %}
    methods (Static)
        function yes=enabled(G)
            if isstruct(G)
                yes=isfield(G,'gateSafetyEnabled') && G.gateSafetyEnabled;
            else
                yes=G.isDefined('gateSafetyEnabled') && G.gateSafetyEnabled;
            end
        end

        function dc(voltage)
            validateattributes(voltage,{'numeric'},{'real','finite'});
            assert(all(abs(voltage)<.5,'all'),'GateSafety:DC', ...
                'DC gate voltage must have magnitude <0.5V under the 200us/1ms limit.');
        end

        function R=pg(P)
            validateattributes([P.V_up P.V_dn],{'numeric'},{'real','finite','>=',-2.5,'<=',2.5});
            validateattributes(P.t_pulse,{'numeric'},{'scalar','real','finite','positive'});
            validateattributes(P.t_edge,{'numeric'},{'scalar','real','finite','positive'});
            validateattributes(P.t_period,{'numeric'},{'scalar','real','finite','>=',1e-3});
            % SPT width=t_pulse+t_edge, leading/trailing=.8*t_edge.
            % Counting t_pulse+2*t_edge bounds the entire physical pulse.
            exposure=P.t_pulse+2*P.t_edge;
            assert(exposure<=200e-6,'GateSafety:Exposure', ...
                'PG full-edge bound %.9gus exceeds 200us.',exposure*1e6);
            R=struct(maxAbsVoltage=max(abs([P.V_up P.V_dn])), ...
                maxHighTime=exposure,window=1e-3,limit=200e-6,conservative=true);
        end

        function R=alwg(C)
            D=Utils.decodeALWG(C.pattern_binary,C.sequence_binary, ...
                struct(sequence_indices=1,max_segments=1e6));
            S=D.waveforms(1).segments;
            peak=max(abs(S(:,3:4)),[],'all');
            assert(peak<=2.5,'GateSafety:Voltage', ...
                'Programmed gate magnitude %.9gV exceeds 2.5V.',peak);
            Utils.GateSafety.dc([S(1,3) S(end,4)]);
            intervals=zeros(0,2);
            % Exact linear crossing on each polarity; constant .5V counts too.
            for polarity=[-1 1]
                a=polarity*S(:,3); b=polarity*S(:,4);
                lo=zeros(size(a)); hi=ones(size(a));
                rising=a<.5 & b>=.5; falling=a>=.5 & b<.5;
                lo(rising)=(.5-a(rising))./(b(rising)-a(rising));
                hi(falling)=(.5-a(falling))./(b(falling)-a(falling));
                use=max(a,b)>=.5 & hi>lo;
                start=S(:,1)+(S(:,2)-S(:,1)).*lo;
                stop=S(:,1)+(S(:,2)-S(:,1)).*hi;
                intervals=[intervals;start(use) stop(use)]; %#ok<AGROW>
            end
            intervals=sortrows(intervals,1);
            period=D.sequenceDuration+D.boundarySetup;
            if isempty(intervals)
                worst=0; worstStart=0;
            else
                % Wrap setup holds the below-threshold final level.
                edges=reshape(intervals.',[],1);
                values=reshape([zeros(size(intervals,1),1) diff(intervals,1,2)].',[],1);
                integral=cumsum(values);
                % At a start edge integral has accumulated previous intervals;
                % at an end edge it additionally includes this interval.
                x=[0;edges;period]; y=[0;integral;integral(end)];
                [x,keep]=unique(x,'last'); y=y(keep);
                high=integral(end); window=1e-3;
                % Window integral changes slope only at an edge or edge-window.
                candidates=unique([0;mod(edges,period);mod(edges-window,period)]);
                exposure=F(candidates+window)-F(candidates);
                [worst,index]=max(exposure); worstStart=candidates(index);
                assert(worst<=200e-6+1e-12,'GateSafety:Exposure', ...
                    'Gate exposure %.9gus exceeds 200us in a sliding 1ms window at %.9gs.', ...
                    worst*1e6,worstStart);
            end
            R=struct(maxAbsVoltage=peak,maxHighTime=worst,window=1e-3, ...
                limit=200e-6,worstWindowStart=worstStart,period=period, ...
                threshold=.5,bothPolarities=true,conservativePeriodic=true);

            function value=F(t)
                n=floor(t/period); phase=t-n*period;
                value=n*high+interp1(x,y,phase,'linear');
            end
        end
    end
end
