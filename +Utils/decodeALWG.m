function D=decodeALWG(patternBinary,sequenceBinary,options)
% Decode and validate B1500 SPGU ALW/ALS bytes into exact piecewise-linear sequence waveforms.
%{
  D=Utils.decodeALWG(ALW,ALS[,options]); inputs are raw byte vectors sent by
  writeBinary, WITHOUT ASCII ALW/ALS commands or IEEE block wrappers. Numeric
  integer bytes 0..255 or uint8 are accepted (row or column). No hardware I/O.

  SOURCE: B1500 Programming Guide Ed.15, printed pp.2-59..2-63 (PDF147..151),
  Tables2-4/2-5, SPRM count range(PDF513), SPGU errors2152..2158(PDF593).
  Big endian, signed int32
  microvolts, 1mV resolution; time low31bits in ns, 10ns resolution, max
  671088630ns. High time-word bit is pulse-switch closed. Headers20bytes,
  patterns/sequence entries1..512, vectors+patterns<=1024, repeats1..1048576.
  ONLY PROTOCOL CORRECTION: wire indices are ZERO BASED: the first serialized
  pattern is0, the second1, etc. No indices are reserved and no pattern has a
  special idle/user meaning. Do not implement Table2-5's 1-based example.
  PulseTrainALWG's choice to serialize two idle patterns first belongs solely
  to that encoder; the decoder makes no such assumption.
  Each vector ramps from previous point (first from pattern initial voltage).
  Different INDEX inserts50ns holding previous final voltage; same index has
  no delay, including across entry/outer sequence boundaries. Pattern initial
  voltage is reapplied at each pattern start; unequal endpoints imply jumps.

  options struct (unknown fields are errors):
    repeat=1: outer SPRM1 count, NOT encoded in ALS; integer1..1e6.
    sequence_indices=[]: all outer repeats, or explicitly selected 1-based
      run numbers (NOT wire pattern indices). e.g.[1 2 100].
    time_range=[0 Inf]: seconds relative to EACH selected sequence boundary;
      clip exactly, interpolate endpoints, skip repetitions outside range.
    max_segments=200000: cap total expanded output segments; no downsampling.
      Constant repetitions collapse exactly, allowing hours-long holds. For
      too many nonconstant pulses choose a smaller time_range/sequence_indices.
    throw_on_error=true: false returns valid=false,error.identifier/message.
    trigger_state=0: external STGP0..3 setting. triggerRuns stores compact
      [firstTimeSeconds,periodSeconds,count] runs, never millions of markers.

  OUTPUT: valid,binaryValid,error,warnings,options,patterns,entries,sequenceDuration,
    boundarySetup,totalDuration,repeat,sequence_indices,segmentColumns,
    waveforms(k): sequenceIndex,absoluteStart,duration,segments,timeVector,
      voltage,pulseSwitchClosed,triggerRuns.
    segments=[start,end,Vstart,Vend,switchClosed,patternIndex,entryIndex,kind]
      time in seconds; kind0=vector,1=50ns setup,2=exact constant-repeat merge.
    Duplicate time points preserve discontinuous voltage jumps. pulse-switch
    bits are reported separately (0/1 on vectors, NaN on setup holds: the
    manual specifies setup voltage but not the switch bit during setup).
    voltage is PROGRAMMED generator voltage,
    not a prediction of load voltage while a switch is open. ODSW/load/analog
    settling and initial output before SRP/after SPP are external, not in bytes.
    sequenceDuration excludes wrap setup; repeat>1 adds boundarySetup before
    later sequences. absoluteStart is before that wrap setup. No setup is
    inserted before the first-ever pattern. STGP1 is at first pattern start;
    this ideal trigger timeline does not model analog trigger latency.
%}
if nargin<3, options=struct(); end
D=struct(valid=false,binaryValid=false,error=struct(),warnings={{}});
try
    O=struct(repeat=1,sequence_indices=[],time_range=[0 Inf], ...
        max_segments=200000,throw_on_error=true,trigger_state=0);
    if ~isstruct(options)||~isscalar(options), error('ALWG:Options','options must be a scalar struct.'); end
    names=fieldnames(options);
    for k=1:numel(names)
        if ~isfield(O,names{k}), error('ALWG:Options','Unknown option %s.',names{k}); end
        O.(names{k})=options.(names{k});
    end
    require(isscalar(O.throw_on_error)&&ismember(O.throw_on_error,[0 1]),'Options','throw_on_error must be logical.');
    require(isnumeric(O.repeat)&&isreal(O.repeat)&&isscalar(O.repeat)&&isfinite(O.repeat)&& ...
        O.repeat==fix(O.repeat)&&O.repeat>=1&&O.repeat<=1e6,'Options','repeat must be integer 1..1e6 (SPRM1).');
    require(isnumeric(O.max_segments)&&isreal(O.max_segments)&&isscalar(O.max_segments)&&isfinite(O.max_segments)&& ...
        O.max_segments==fix(O.max_segments)&&O.max_segments>=1,'Options','max_segments must be a positive integer.');
    require(isnumeric(O.time_range)&&isreal(O.time_range)&&numel(O.time_range)==2&& ...
        isfinite(O.time_range(1))&&O.time_range(1)>=0&&O.time_range(2)>O.time_range(1), ...
        'Options','time_range must be [finite nonnegative start, larger end].');
    require(isscalar(O.trigger_state)&&ismember(O.trigger_state,0:3),'Options','trigger_state must be 0..3.');
    O.repeat=double(O.repeat); O.max_segments=double(O.max_segments);
    O.time_range=double(O.time_range(:).');
    a=bytes(patternBinary,'ALW'); b=bytes(sequenceBinary,'ALS');
    np=header(a,'ALW'); ne=header(b,'ALS'); pos=21; nvTotal=0;
    patterns=struct('index',{},'initialVoltage',{},'levels',{},'ticks',{}, ...
        'switchClosed',{},'durationTicks',{},'byteOffset',{});
    for k=1:np
        need(a,pos,6,sprintf('ALW pattern %d header',k-1));
        nv=word(a,pos,2); initial=voltage(a,pos+2,sprintf('pattern %d initial',k-1));
        require(nv>=1&&nv<=1023,'VectorCount', ...
            'ALW byte %d: pattern %d has %d vectors; expected 1..1023.',pos,k-1,nv);
        nvTotal=nvTotal+nv;
        require(nvTotal+np<=1024,'Memory','ALW byte %d: %d vectors + %d patterns exceed 1024.',pos,nvTotal,np);
        offset=pos; pos=pos+6; need(a,pos,8*nv,sprintf('ALW pattern %d vectors',k-1));
        levels=zeros(nv,1); ticks=levels; closed=false(nv,1);
        for j=1:nv
            levels(j)=voltage(a,pos,sprintf('pattern %d vector %d',k-1,j));
            w=word(a,pos+4,4); closed(j)=w>=2^31; ns=mod(w,2^31);
            require(ns>=10&&ns<=671088630&&mod(ns,10)==0,'VectorTime', ...
                'ALW byte %d: pattern %d vector %d time=%gns; require 10..671088630ns in 10ns steps (2157).', ...
                pos+4,k-1,j,ns);
            ticks(j)=ns/10; pos=pos+8;
        end
        patterns(k)=struct(index=k-1,initialVoltage=initial,levels=levels,ticks=ticks, ...
            switchClosed=closed,durationTicks=sum(ticks),byteOffset=offset);
    end
    require(pos==numel(a)+1,'Length','ALW byte %d: %d trailing bytes after %d declared patterns.',pos,numel(a)-pos+1,np);
    require(numel(b)==20+6*ne,'Length','ALS length=%d; header declares %d entries, expected %d bytes.',numel(b),ne,20+6*ne);
    entries=struct('patternIndex',{},'repeat',{},'setupTicks',{},'startTick',{},'endTick',{});
    cursor=0; prev=-1;
    for k=1:ne
        pos=21+(k-1)*6; index=word(b,pos,2); count=word(b,pos+2,4);
        require(index<np,'PatternIndex','ALS byte %d: entry %d references index %d; legal ZERO-BASED indices are 0..%d (2153).',pos,k,index,np-1);
        require(count>=1&&count<=1048576,'RepeatCount', ...
            'ALS byte %d: entry %d repeat=%g; require 1..1048576 (2154).',pos+2,k,count);
        gap=5*(prev>=0&&prev~=index); cursor=cursor+gap;
        entries(k)=struct(patternIndex=index,repeat=count,setupTicks=gap,startTick=cursor, ...
            endTick=cursor+patterns(index+1).durationTicks*count);
        cursor=entries(k).endTick; prev=index;
    end
    boundary=5*(entries(end).patternIndex~=entries(1).patternIndex);
    D.binaryValid=true; D.options=O; D.patterns=patterns; D.entries=entries;
    D.sequenceDuration=cursor*1e-8; D.boundarySetup=boundary*1e-8;
    D.totalDuration=(cursor*O.repeat+boundary*(O.repeat-1))*1e-8; D.repeat=O.repeat;
    require(cursor+boundary<=flintmax,'TimePrecision', ...
        'Valid binary sequence exceeds exact double 10ns tick arithmetic; reduce encoded repeats for preview.');
    D.segmentColumns={'start','end','Vstart','Vend','switchClosed','patternIndex','entryIndex','kind'};
    indices=O.sequence_indices;
    if isempty(indices), indices=1:O.repeat; end
    require(isnumeric(indices)&&isreal(indices)&&isvector(indices)&&all(isfinite(indices))&& ...
        all(indices==fix(indices)&indices>=1&indices<=O.repeat),'Options','sequence_indices must be run numbers 1..repeat.');
    indices=double(indices);
    require(numel(indices)<=O.max_segments,'PreviewLimit','Too many selected sequences; select fewer sequence_indices.');
    require(max(indices)*cursor+max(0,max(indices)-1)*boundary<=flintmax,'TimePrecision', ...
        'Selected absolute sequence positions exceed exact double 10ns tick arithmetic; choose earlier sequence_indices.');
    D.sequence_indices=indices; used=0;
    if any(arrayfun(@(p)~all(p.switchClosed),patterns))
        D.warnings{end+1}='Open pulse-switch bits exist: voltage is programmed voltage, not load voltage.';
    end
    discontinuity=false;
    for k=1:ne
        p=patterns(entries(k).patternIndex+1);
        if entries(k).repeat>1 && p.levels(end)~=p.initialVoltage, discontinuity=true; end
        prior=mod(k-2,ne)+1; q=patterns(entries(prior).patternIndex+1);
        if (k>1||O.repeat>1)&&q.levels(end)~=p.initialVoltage, discontinuity=true; end
    end
    if discontinuity, D.warnings{end+1}='Pattern initial voltage differs from preceding endpoint: waveform contains instantaneous programmed jumps.'; end
    waveforms=struct('sequenceIndex',{},'absoluteStart',{},'duration',{},'segments',{}, ...
        'timeVector',{},'voltage',{},'pulseSwitchClosed',{},'triggerRuns',{});
    for ri=indices(:).'
        wrap=boundary*(ri>1); absolute=((ri-1)*cursor+max(0,ri-2)*boundary)*1e-8;
        duration=cursor+wrap; lo=O.time_range(1)*1e8; hi=min(O.time_range(2)*1e8,duration);
        segments=zeros(0,8); triggers=zeros(0,3);
        last=patterns(entries(end).patternIndex+1); lastV=last.levels(end);
        if ri==1, lastV=patterns(entries(1).patternIndex+1).initialVoltage; end
        if wrap>0, append(0,wrap,lastV,lastV,NaN,entries(1).patternIndex,1,1); end
        for ei=1:ne
            e=entries(ei); p=patterns(e.patternIndex+1); first=e.startTick+wrap;
            if e.setupTicks>0, append(first-e.setupTicks,first,lastV,lastV,NaN,e.patternIndex,ei,1); end
            changed=ei>1&&entries(ei-1).patternIndex~=e.patternIndex;
            if ei==1, changed=ri==1||boundary>0; end
            if O.trigger_state==1&&ei==1
                triggers(end+1,:)=[first*1e-8 0 1]; %#ok<AGROW>
            elseif O.trigger_state==2&&changed
                triggers(end+1,:)=[first*1e-8 0 1]; %#ok<AGROW>
            elseif O.trigger_state==3
                triggers(end+1,:)=[first*1e-8 p.durationTicks*1e-8 e.repeat]; %#ok<AGROW>
            end
            d=p.durationTicks;
            if all(p.levels==p.initialVoltage)&&all(p.switchClosed==p.switchClosed(1))
                append(first,first+d*e.repeat,p.initialVoltage,p.initialVoltage,p.switchClosed(1),e.patternIndex,ei,2);
            else
                from=max(0,floor((lo-first)/d)); to=min(e.repeat-1,ceil((hi-first)/d)-1);
                require(used+max(0,to-from+1)<=O.max_segments,'PreviewLimit', ...
                    'Expanded nonconstant repeats exceed max_segments=%d; reduce time_range or sequence_indices.',O.max_segments);
                for rep=from:to
                    tick=first+rep*d; v=p.initialVoltage;
                    for vi=1:numel(p.ticks)
                        append(tick,tick+p.ticks(vi),v,p.levels(vi),p.switchClosed(vi),e.patternIndex,ei,0);
                        tick=tick+p.ticks(vi); v=p.levels(vi);
                    end
                end
            end
            lastV=p.levels(end);
        end
        segments(:,1:2)=segments(:,1:2)*1e-8;
        waveforms(end+1)=struct(sequenceIndex=ri,absoluteStart=absolute,duration=duration*1e-8, ...
            segments=segments,timeVector=reshape(segments(:,1:2).',[],1), ...
            voltage=reshape(segments(:,3:4).',[],1), ...
            pulseSwitchClosed=repelem(segments(:,5),2),triggerRuns=triggers); %#ok<AGROW>
    end
    D.waveforms=waveforms; D.valid=true;
catch ex
    if ~startsWith(ex.identifier,'ALWG:'), rethrow(ex); end
    D.error=struct(identifier=ex.identifier,message=ex.message);
    if ~exist('O','var')||O.throw_on_error, rethrow(ex); end
end
    function append(t0,t1,v0,v1,closed,index,entry,kind)
        left=max(t0,lo); right=min(t1,hi);
        if right<=left, return; end
        require(used<O.max_segments,'PreviewLimit','Expanded vectors exceed max_segments=%d; narrow time_range/sequence_indices.',O.max_segments);
        slope=(v1-v0)/(t1-t0);
        segments(end+1,:)=[left right v0+slope*(left-t0) v0+slope*(right-t0) closed index entry kind];
        used=used+1;
    end
end

function require(ok,id,varargin)
if ~ok, error(['ALWG:' id],varargin{:}); end
end
function b=bytes(input,label)
require(isnumeric(input)&&isreal(input)&&isvector(input)&&~isempty(input)&& ...
    all(isfinite(input))&&all(input==fix(input)&input>=0&input<=255), ...
    'Bytes','%s must be a nonempty raw byte vector of integers 0..255.',label);
b=double(input(:).');
end
function n=header(b,label)
need(b,1,20,[label ' global header']);
require(b(1)==0&&b(2)==0,'Header','%s bytes 1..2: unsupported module/revision %d/%d (expected 0/0).',label,b(1),b(2));
require(all(b(5:20)==0),'Reserved','%s bytes 5..20: reserved header bits must be zero.',label);
n=word(b,3,2); require(n>=1&&n<=512,'HeaderCount','%s byte 3: count=%d; require 1..512.',label,n);
end
function need(b,pos,n,label)
require(pos+n-1<=numel(b),'Truncated','%s at byte %d needs %d bytes; only %d remain.',label,pos,n,max(0,numel(b)-pos+1));
end
function n=word(b,pos,count)
n=b(pos:pos+count-1)*256.^(count-1:-1:0).';
end
function v=voltage(b,pos,label)
w=word(b,pos,4); if w>=2^31, w=w-2^32; end
require(abs(w)<=40000000&&mod(w,1000)==0,'Voltage', ...
    'ALW byte %d: %s = %g microvolts; require +/-40V in 1mV steps (2158).',pos,label,w);
v=w/1e6;
end
