classdef ALWGPreview < TestModes.BaseMode
    % Validate and plot an ALWG pulse generator's actual binary cache without running hardware.
    %{
    OFFLINE DEBUG MODE
      Instantiate the selected pulseGeneratorMode with EMPTY hardware handles,
      read CachedALWG.pattern_binary/sequence_binary, decode via Utils.decodeALWG.
      NEVER call generator.run(), pattern(), driver constructors or I/O methods.
      Only concrete PulseGenerator subclasses with a binary cache are supported.
      Even when real handles are supplied to this mode they are not forwarded.

    INPUTS .self
      pulseGeneratorMode='PulseTrainDescVBlock' (short name or TestModes.name).
      preview_count=2: first min(preview_count,SPRM repeat) outer sequences.
      sequence_indices=[]: explicit run numbers override preview_count.
      time_range=[0 Inf] seconds relative to each sequence, max_segments=200000.
      Child settings use .<pulseGeneratorMode>.self (normal nested override tree).
      The child's repeat and trigger_state are EXTERNAL SPRM/STGP metadata,
      not values contained in ALS. No point decimation: preview budget failures
      ask for a smaller time_range/selected sequence set. Long constant holds
      merge exactly; zooming does not iterate over all preceding repetitions.

    USAGE (no ExpScript/hardware connection needed)
      o.ALWGPreview.self=struct(pulseGeneratorMode='PulseTrainDescVBlock');
      o.ALWGPreview.PulseTrainDescVBlock.self=struct(block_repeat=2,repeat=2);
      m=TestModes.ALWGPreview([],[],o); m.run();
      D=Utils.decodeALWG(m.Results.pattern_binary,m.Results.sequence_binary);
      For dashboard use B1500_on=false,MSO44_on=false. Do not run main_exp just
      to preview; direct construction above makes no Data folder/catalog entry.

    OUTPUT / PLOT
      Results decoded fields + pulseGeneratorMode,generatorParams,raw binaries.
      Full parse errors identify block/byte/pattern/vector, before any plot.
      Plot: selected sequences in separate lanes, exact piecewise-linear voltage
      plus ideal trigger markers. The right axis labels the outer run index.
      50ns setup holds are actual segments; use time_range to inspect them.
      Programmed voltage only: ODSW, load/analog response, startup latency and
      post-SPP cleanup are external. Open switch flags remain in decoded data.
      Standalone run opens a figure unless NoFig=true; Logger uses normal hooks.
    %}
    properties
        Generator
        PreviewFigure
    end
    methods (Static)
        function D=default_param_list()
            D.self=struct(pulseGeneratorMode='PulseTrainDescVBlock', ...
                preview_count=2,sequence_indices=[],time_range=[0 Inf],max_segments=200000);
        end
        function plotResults(ax,R)
            if ~isfield(R,'waveforms'), return; end
            hold(ax,'on'); colors=lines(max(1,numel(R.waveforms)));
            % Use all programmed levels for a common lane scale.
            values=[R.patterns.initialVoltage].';
            for k=1:numel(R.patterns), values=[values;R.patterns(k).levels(:)]; end %#ok<AGROW>
            low=min(values(:)); high=max(values(:)); span=max(1,high-low); spacing=1.3*span;
            ticks=zeros(1,numel(R.waveforms)); labels=cell(size(ticks));
            for k=1:numel(R.waveforms)
                W=R.waveforms(k); offset=(k-1)*spacing; ticks(k)=offset;
                labels{k}=sprintf('Sequence %d',W.sequenceIndex);
                plot(ax,W.timeVector,W.voltage+offset,'Color',colors(k,:), ...
                    'LineWidth',1.2,'DisplayName',sprintf('Sequence %d (absolute start %.9gs)',W.sequenceIndex,W.absoluteStart));
                count=0;
                for j=1:size(W.triggerRuns,1)
                    run=W.triggerRuns(j,:);
                    if run(2)>0
                        first=max(0,ceil((R.previewTimeRange(1)-run(1))/run(2)));
                        last=min(run(3)-1,floor((R.previewTimeRange(2)-run(1))/run(2)));
                    else, first=0; last=0;
                    end
                    for ti=first:min(last,first+100-count-1)
                        t=run(1)+ti*run(2);
                        if t>=R.previewTimeRange(1)&&t<=R.previewTimeRange(2)
                            plot(ax,[t t],[low-.08*span high+.08*span]+offset,':', ...
                                'Color',[.8 .2 .2],'HandleVisibility','off'); count=count+1;
                        end
                    end
                    if count>=100, break; end
                end
            end
            xlabel(ax,'Time from each sequence boundary [s]');
            ylabel(ax,'Programmed voltage [V]; vertically offset by sequence');
            title(ax,sprintf('%s | %d patterns, %d entries | T=%.9gs, wrap(if repeated)=%.0fns', ...
                R.pulseGeneratorMode,numel(R.patterns),numel(R.entries),R.sequenceDuration,R.boundarySetup*1e9), ...
                'Interpreter','none');
            grid(ax,'on'); legend(ax,'show','Location','best');
            if numel(ticks)>1
                yyaxis(ax,'right'); set(ax,'YTick',ticks,'YTickLabel',labels);
                ylim(ax,[low-.2*span high+(numel(ticks)-1)*spacing+.2*span]);
                yyaxis(ax,'left');
                ylim(ax,[low-.2*span high+(numel(ticks)-1)*spacing+.2*span]);
            end
            hold(ax,'off');
        end
    end
    methods
        function obj=ALWGPreview(b15,scope,overrides,pathArray,logger)
            if nargin<5, logger=[]; end
            if nargin<4, pathArray={}; end
            if nargin<3, overrides=struct(); end
            obj@TestModes.BaseMode(b15,scope,overrides,pathArray,logger);
            obj.prepareGenerator();
        end
    end
    methods (Access=protected)
        function runExp(obj)
            obj.prepareGenerator(); P=obj.getParam(); child=obj.Generator.getParam();
            requireCount(P.preview_count,'preview_count');
            C=obj.Generator.CachedALWG;
            for key={'pattern','sequence'}
                name=key{1}; bytes=C.([name '_binary']);
                if isfield(C,[name '_bytes'])&&C.([name '_bytes'])~=numel(bytes)
                    error('ALWGPreview:ByteCount','%s_bytes disagrees with actual raw byte count.',name);
                end
            end
            indices=P.sequence_indices;
            if isempty(indices), indices=1:min(P.preview_count,child.repeat); end
            trigger=0; if isprop(child,'trigger_state'), trigger=child.trigger_state; end
            D=Utils.decodeALWG(C.pattern_binary,C.sequence_binary,struct(repeat=child.repeat, ...
                sequence_indices=indices,time_range=P.time_range,max_segments=P.max_segments,trigger_state=trigger));
            D.pulseGeneratorMode=obj.Generator.getShortName(); D.generatorParams=child.toStruct();
            D.pattern_binary=C.pattern_binary; D.sequence_binary=C.sequence_binary;
            D.previewTimeRange=P.time_range; obj.Results.copyFrom(D);
            fprintf('ALWG valid: %s, %d patterns, %d entries, one sequence %.12g s, wrap(if repeated) %.0f ns.\n', ...
                D.pulseGeneratorMode,numel(D.patterns),numel(D.entries),D.sequenceDuration,D.boundarySetup*1e9);
            for k=1:numel(D.warnings), fprintf('ALWG note: %s\n',D.warnings{k}); end
            if ~obj.NoFig&&isempty(obj.Logger)
                obj.PreviewFigure=figure('Name',['ALWG preview: ' D.pulseGeneratorMode]);
                obj.plotResults(axes(obj.PreviewFigure),D);
            else
                obj.updateMonitor(); obj.saveMonitor();
            end
        end
    end
    methods (Access=private)
        function prepareGenerator(obj)
            P=obj.getParam(); name=char(P.pulseGeneratorMode);
            if startsWith(name,'TestModes.'), name=name(11:end); end
            if ~isvarname(name), error('ALWGPreview:Generator','Use a concrete TestModes PulseGenerator short name.'); end
            qualified=['TestModes.' name]; classMeta=meta.class.fromName(qualified);
            if isempty(classMeta)||classMeta.Abstract||~isPulse(classMeta)
                error('ALWGPreview:Generator','%s must be a concrete PulseGenerator subclass.',qualified);
            end
            if isempty(obj.Generator)||~strcmp(class(obj.Generator),qualified)
                obj.Generator=feval(qualified,[],[],obj.Params,obj.getFullPath(),[]);
            end
            if ~isprop(obj.Generator,'CachedALWG')|| ...
                    ~isstruct(obj.Generator.CachedALWG)|| ...
                    ~all(isfield(obj.Generator.CachedALWG,{'pattern_binary','sequence_binary'}))
                error('ALWGPreview:Unsupported','%s has no ALW/ALS binary cache; PG/MUMD payloads are unsupported.',qualified);
            end
        end
    end
end
function yes=isPulse(meta)
yes=strcmp(meta.Name,'TestModes.PulseGenerator');
for k=1:numel(meta.SuperclassList)
    yes=yes||isPulse(meta.SuperclassList(k));
end
end
function requireCount(n,name)
validateattributes(n,{'numeric'},{'scalar','integer','positive','finite'},'',name);
end
