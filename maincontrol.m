function maincontrol(action, queueRoot)
% Run a bounded, at-most-once project task queue over the existing file share.
%{
ROLE
  Windows-side fallback when SSH is unavailable. Start once from the project:
  matlab -batch maincontrol
  No network listener, service installation, credential storage or new rights.
  Project code is still deployed only through GitHub. The existing authenticated
  share carries requests/results under Data/RemoteControl/Queue/v1.
INPUTS
  action: 'serve' (default, idle timeout30min) or 'once' (one queued request).
  queueRoot: default queue above; an optional isolated Data/RemoteControl/Tests
  subfolder is permitted for offline integration checks.
PROTOCOL
  inbox/<UUID>.json -> claimed/<UUID>.json (atomic same-share rename), then
  results/<UUID>.json. A claimed ID is NEVER executed again, including after a
  worker restart or lost response. A crashed/uncertain job needs human review.
  Requests expire within10min and bind to the deployed Git revision. 'run' also
  binds to a reviewed SHA256 of main_test.m/main_exp.m/main_anl.m, or a uniquely
  named .m under Data/RemoteControl/Probes. No shell commands or parameter/code
  strings are accepted. A probe is executable code, not a hardware sandbox.
  Types: ping, run, shutdown. Shutdown is processed between jobs only; it never
  interrupts hardware. Result 'returned' means script returned, NOT that all
  experimental quality/count/data requirements passed. Inspect actual outputs.
LOCKING / SAFETY
  One worker owns worker.lock. Each run also takes the SAME active.lock as SSH
  helpers (Windows FileShare.None). Desktop MATLAB remains outside this lock:
  confirm it is idle and scope control pages closed before submitting hardware.
  A worker crash leaves claimed requests untouched; never resubmit a hardware
  job automatically. Check worker.json, job result, experiment log and instruments.
OUTPUT
  worker.json: phase, PID, timestamp, revision; heartbeat updates while idle.
  Results: ID, state, timestamps, revision, error details, entry/script hash.
  Script output remains in normal MATLAB/DataLogger locations. Worker console
  can be redirected to a Data/RemoteControl log when launched from PowerShell.
  Revision reads use Git metadata directly (no process per heartbeat/ping).
  Execution's clean-worktree check runs from a local temporary cwd so Windows
  cmd.exe cannot prepend an unsupported-UNC-cwd warning to the Git result.
%}
if nargin<1, action='serve'; end
assert(ismember(string(action),["serve","once"]),'Control:Action','Unknown worker action.');
root=fileparts(mfilename('fullpath')); control=fullfile(root,'Data','RemoteControl');
if nargin<2
    queueRoot=fullfile(control,'Queue','v1');
else
    canonical=char(java.io.File(queueRoot).getCanonicalPath());
    tests=char(java.io.File(fullfile(control,'Tests')).getCanonicalPath());
    assert(startsWith(canonical,[tests filesep]),'Control:TestPath','Custom queues must be isolated Tests subfolders.');
    queueRoot=canonical;
end
for name={'inbox','claimed','results'}
    folder=fullfile(queueRoot,name{1}); if ~isfolder(folder), mkdir(folder); end
end
workerLock=takeLock(fullfile(queueRoot,'worker.lock')); %#ok<NASGU>
old=pwd; cd(root); cwdCleanup=onCleanup(@()cd(old)); %#ok<NASGU>
revision=gitRevision(root); idle=tic;
status=struct('schema',1,'pid',feature('getpid'),'phase','idle', ...
    'revision',revision,'job_id','','updated_utc','');
finish=onCleanup(@()stoppedStatus(queueRoot,status)); %#ok<NASGU>
while true
    status.phase='idle'; status.job_id=''; writeStatus(queueRoot,status);
    pending=dir(fullfile(queueRoot,'inbox','*.json'));
    if isempty(pending)
        if strcmp(action,'once') || toc(idle)>1800, return; end
        pause(1); continue
    end
    [~,order]=sort({pending.name}); pending=pending(order);
    file=pending(1).name; id=erase(file,'.json');
    assert(~isempty(regexp(id,'^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$','once')), ...
        'Control:ID','Unexpected request filename; inspect inbox manually.');
    source=fullfile(queueRoot,'inbox',file); claimed=fullfile(queueRoot,'claimed',file);
    if isfile(claimed) || isfile(fullfile(queueRoot,'results',file))
        error('Control:Duplicate','ID already claimed/completed; request left unexecuted: %s',id);
    end
    [ok,message]=movefile(source,claimed); assert(ok,'Control:Claim','%s',message);
    result=struct('schema',1,'id',id,'state','claimed','revision',revision, ...
        'started_utc',utcNow(),'finished_utc','','entry','','sha256','','error_id','','error','');
    writeJSON(fullfile(queueRoot,'results',file),result);
    status.phase='running'; status.job_id=id; writeStatus(queueRoot,status);
    stop=false;
    try
        info=dir(claimed); assert(info.bytes<=65536,'Control:Size','Oversized request.');
        q=jsondecode(fileread(claimed));
        assert(q.schema==1 && strcmp(q.id,id),'Control:Request','Invalid request identity/schema.');
        nowSeconds=posixtime(datetime('now','TimeZone','UTC'));
        assert(isfinite(q.created_epoch) && isfinite(q.expires_epoch) && ...
            q.created_epoch<=nowSeconds+30 && q.expires_epoch>=nowSeconds && ...
            q.expires_epoch-q.created_epoch>0 && q.expires_epoch-q.created_epoch<=600, ...
            'Control:Expired','Request is expired or has invalid lifetime.');
        assert(strcmp(q.revision,revision) && strcmp(gitRevision(root),revision), ...
            'Control:Revision','Revision changed or differs from reviewed request.');
        switch q.type
            case 'ping'
                result.state='pong';
            case 'shutdown'
                result.state='stopped'; stop=true;
            case 'run'
                entry=char(q.entry); normalized=strrep(entry,'\','/');
                main=ismember(normalized,{'main_test.m','main_exp.m','main_anl.m'});
                probe=~isempty(regexp(normalized, ...
                    '^Data/RemoteControl/Probes/[0-9a-f-]+/probe_[a-zA-Z0-9_]+\.m$','once'));
                assert(main || probe,'Control:Entry','Entry is outside the fixed allowlist.');
                path=fullfile(root,strrep(normalized,'/',filesep));
                actual=sha256(path);
                assert(strcmpi(q.sha256,actual),'Control:Hash','Script differs from reviewed SHA256.');
                assert(ispc,'Control:Platform','Execution jobs require the Windows workstation.');
                result.entry=normalized; result.sha256=actual;
                executionLock=takeLock(fullfile(control,'active.lock'));
                [gitCode,dirty]=gitStatus(root);
                assert(gitCode==0 && isempty(strtrim(dirty)), ...
                    'Control:Dirty','Refusing execution from a modified project worktree.');
                writeJSON(fullfile(queueRoot,'results',file),result);
                fprintf('CONTROL_JOB_BEGIN %s %s\n',id,normalized);
                executeScript(root,path,probe);
                clear executionLock
                result.state='returned';
            otherwise
                error('Control:Type','Unknown task type.');
        end
    catch ME
        clear executionLock
        result.state='failed'; result.error_id=ME.identifier;
        result.error=getReport(ME,'extended','hyperlinks','off');
    end
    result.finished_utc=utcNow(); writeJSON(fullfile(queueRoot,'results',file),result);
    fprintf('CONTROL_JOB_END %s %s\n',id,result.state); idle=tic;
    if stop || strcmp(action,'once'), return; end
end
end

function executeScript(projectRoot,path,isProbe)
cd(projectRoot);
if isProbe
    [folder,name]=fileparts(path); addpath(folder);
    cleanup=onCleanup(@()rmpath(folder)); %#ok<NASGU>
    eval(name); % Identifier/path constrained above; SHA binds reviewed probe.
else
    run(path); % Isolated function workspace: dashboard clear cannot clear worker.
end
end

function cleanup=takeLock(path)
if ispc
    stream=System.IO.File.Open(path,System.IO.FileMode.OpenOrCreate, ...
        System.IO.FileAccess.ReadWrite,System.IO.FileShare.None);
    cleanup=onCleanup(@()stream.Dispose());
else
    file=java.io.RandomAccessFile(path,'rw'); channel=file.getChannel();
    try
        lock=channel.tryLock(); assert(~isempty(lock),'Control:Busy','Lock is held.');
    catch ME
        channel.close(); file.close(); rethrow(ME)
    end
    cleanup=onCleanup(@()releaseJava(lock,channel,file));
end
end
function releaseJava(lock,channel,file)
lock.release(); channel.close(); file.close();
end
function revision=gitRevision(root)
gitDir=fullfile(root,'.git');
assert(isfolder(gitDir),'Control:Git','Worker requires a project checkout with a .git directory.');
head=strtrim(fileread(fullfile(gitDir,'HEAD')));
if ~isempty(regexp(head,'^[0-9a-f]{40}$','once'))
    revision=head; return
end
token=regexp(head,'^ref: (refs/heads/[A-Za-z0-9_./-]+)$','tokens','once');
assert(~isempty(token) && ~contains(token{1},'..'),'Control:Git','Unexpected Git HEAD.');
ref=token{1}; path=fullfile(gitDir,strrep(ref,'/',filesep)); revision='';
if isfile(path)
    revision=strtrim(fileread(path));
elseif isfile(fullfile(gitDir,'packed-refs'))
    rows=splitlines(string(fileread(fullfile(gitDir,'packed-refs'))));
    for k=1:numel(rows)
        fields=strsplit(strtrim(char(rows(k))));
        if numel(fields)==2 && strcmp(fields{2},ref), revision=fields{1}; break; end
    end
end
assert(~isempty(regexp(revision,'^[0-9a-f]{40}$','once')), ...
    'Control:Git','Cannot establish deployed Git revision from metadata.');
end
function [code,out]=gitStatus(root)
assert(~contains(root,'"'),'Control:Path','Unsupported repository path.');
old=pwd; cleanup=onCleanup(@()cd(old)); cd(tempdir); %#ok<NASGU>
[code,out]=system(sprintf('git -C "%s" status --porcelain 2>&1',root));
end
function hash=sha256(path)
fid=fopen(path,'rb'); assert(fid>=0,'Control:File','Cannot read reviewed entry.');
c=onCleanup(@()fclose(fid)); bytes=fread(fid,inf,'*uint8'); %#ok<NASGU>
digest=java.security.MessageDigest.getInstance('SHA-256'); digest.update(bytes);
hash=lower(reshape(dec2hex(typecast(digest.digest(),'uint8'),2).',1,[]));
end
function writeStatus(root,status)
status.updated_utc=utcNow(); writeJSON(fullfile(root,'worker.json'),status);
end
function stoppedStatus(root,status)
status.phase='stopped'; writeStatus(root,status);
end
function value=utcNow()
value=char(datetime('now','TimeZone','UTC','Format',"yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"));
end
function writeJSON(path,value)
temporary=[path '.' char(java.util.UUID.randomUUID()) '.tmp'];
fid=fopen(temporary,'w'); assert(fid>=0,'Control:Write','Cannot write queue state.');
try
    fwrite(fid,unicode2native(jsonencode(value),'UTF-8'),'uint8'); fclose(fid);
    [ok,message]=movefile(temporary,path,'f'); assert(ok,'Control:Rename','%s',message);
catch ME
    if fid>=0, try, fclose(fid); catch, end, end
    rethrow(ME)
end
end
