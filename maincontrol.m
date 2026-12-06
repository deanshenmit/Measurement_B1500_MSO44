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
  Schema2 requests require an SSHSIG signature in namespace lab-control-v1,
  verified against the EXISTING protected Windows OpenSSH authorized-key file.
  No new key/credential or remote principal is authorized. A private Windows
  user-profile ledger prevents replay even if shared claimed/results are deleted.
  Requests expire within10min and bind to the deployed Git revision. 'run' also
  binds to a reviewed SHA256 of main_test.m/main_exp.m/main_anl.m, or a uniquely
  named .m under Data/RemoteControl/Probes. No shell commands or parameter/code
  strings are accepted. A probe is executable code, not a hardware sandbox.
  Types: ping, run, shutdown. Shutdown is processed between jobs only; it never
  interrupts hardware. A per-job stop marker only requests abort at checkpoints
  in dashboards. Result 'returned' means script returned, NOT that all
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
  Windows uses .NET UUID/SHA256/locks and needs no Java runtime. Custom Tests
  queues use isolated test keys/private ledgers; production never trusts keys
  supplied through the queue. Signature/probe bytes are read once and verified
  probes execute from a private copy to avoid shared-file replacement races.
%}
if nargin<1, action='serve'; end
assert(ismember(string(action),["serve","once"]),'Control:Action','Unknown worker action.');
root=fileparts(mfilename('fullpath')); control=fullfile(root,'Data','RemoteControl');
testQueue=nargin>=2;
if nargin<2
    queueRoot=fullfile(control,'Queue','v1');
else
    canonical=canonicalPath(queueRoot);
    tests=canonicalPath(fullfile(control,'Tests'));
    assert(startsWith(canonical,[tests filesep]),'Control:TestPath','Custom queues must be isolated Tests subfolders.');
    queueRoot=canonical;
end
auth=authorizationContext(queueRoot,testQueue);
privateWorkerLock=takeLock(fullfile(auth.privateRoot,'worker.lock')); %#ok<NASGU>
for name={'inbox','claimed','results'}
    folder=fullfile(queueRoot,name{1}); if ~isfolder(folder), mkdir(folder); end
end
workerLock=takeLock(fullfile(queueRoot,'worker.lock')); %#ok<NASGU>
old=pwd; cd(root); cwdCleanup=onCleanup(@()cd(old)); %#ok<NASGU>
revision=gitRevision(root); idle=tic;
status=struct('schema',2,'pid',feature('getpid'),'phase','idle', ...
    'revision',revision,'job_id','','updated_utc','', ...
    'authorization','existing-openssh-key-signature','private_replay_ledger',true);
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
    result=struct('schema',2,'id',id,'state','claimed','revision',revision, ...
        'started_utc',utcNow(),'finished_utc','','entry','','sha256','','error_id','','error','');
    writeJSON(fullfile(queueRoot,'results',file),result);
    status.phase='running'; status.job_id=id; writeStatus(queueRoot,status);
    stop=false;
    try
        info=dir(claimed); assert(info.bytes<=65536,'Control:Size','Oversized request.');
        payload=readBytes(claimed);
        signatureSource=fullfile(queueRoot,'inbox',[id '.sig']);
        assert(isfile(signatureSource),'Control:Signature','Unsigned request refused.');
        signature=readBytes(signatureSource);
        assert(numel(signature)<=16384,'Control:Signature','Oversized signature.');
        verifySignature(payload,signature,auth);
        [ok,message]=movefile(signatureSource,fullfile(queueRoot,'claimed',[id '.sig']));
        assert(ok,'Control:Claim','%s',message);
        q=jsondecode(native2unicode(payload.','UTF-8'));
        assert(q.schema==2 && strcmp(q.id,id),'Control:Request','Invalid request identity/schema.');
        nowSeconds=posixtime(datetime('now','TimeZone','UTC'));
        assert(isfinite(q.created_epoch) && isfinite(q.expires_epoch) && ...
            q.created_epoch<=nowSeconds+30 && q.expires_epoch>=nowSeconds && ...
            q.expires_epoch-q.created_epoch>0 && q.expires_epoch-q.created_epoch<=600, ...
            'Control:Expired','Request is expired or has invalid lifetime.');
        assert(strcmp(q.revision,revision) && strcmp(gitRevision(root),revision), ...
            'Control:Revision','Revision changed or differs from reviewed request.');
        claimPrivate(auth,id,payload);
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
                scriptBytes=readBytes(path); actual=sha256Bytes(scriptBytes);
                assert(strcmpi(q.sha256,actual),'Control:Hash','Script differs from reviewed SHA256.');
                assert(ispc,'Control:Platform','Execution jobs require the Windows workstation.');
                result.entry=normalized; result.sha256=actual;
                executionLock=takeLock(fullfile(control,'active.lock'));
                [gitCode,dirty]=gitStatus(root);
                assert(gitCode==0 && isempty(strtrim(dirty)), ...
                    'Control:Dirty','Refusing execution from a modified project worktree.');
                writeJSON(fullfile(queueRoot,'results',file),result);
                fprintf('CONTROL_JOB_BEGIN %s %s\n',id,normalized);
                if probe
                    privateProbeDir=fullfile(auth.privateRoot,'probes',id);
                    mkdir(privateProbeDir); [~,probeName,extension]=fileparts(path);
                    privateProbe=fullfile(privateProbeDir,[probeName extension]);
                    writeBytes(privateProbe,scriptBytes);
                    executeScript(root,privateProbe,true);
                else
                    executeDashboard(root,path,fullfile(queueRoot,'stop',[id '.stop']));
                end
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

function executeDashboard(projectRoot,path,stopFile)
previous=getenv('LAB_MEASUREMENT_STOP_FILE');
restore=onCleanup(@()setenv('LAB_MEASUREMENT_STOP_FILE',previous)); %#ok<NASGU>
setenv('LAB_MEASUREMENT_STOP_FILE',stopFile);
Utils.measurementCheckpoint();
executeScript(projectRoot,path,false);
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
function bytes=readBytes(path)
fid=fopen(path,'rb'); assert(fid>=0,'Control:File','Cannot read reviewed file.');
c=onCleanup(@()fclose(fid)); bytes=fread(fid,inf,'*uint8'); %#ok<NASGU>
end
function writeBytes(path,bytes)
fid=fopen(path,'wb'); assert(fid>=0,'Control:File','Cannot write private file.');
c=onCleanup(@()fclose(fid)); fwrite(fid,bytes,'uint8'); %#ok<NASGU>
end
function hash=sha256Bytes(bytes)
if ispc
    digest=System.Security.Cryptography.SHA256.Create();
    cleanup=onCleanup(@()digest.Dispose()); %#ok<NASGU>
    raw=uint8(digest.ComputeHash(bytes));
else
    digest=java.security.MessageDigest.getInstance('SHA-256'); digest.update(bytes);
    raw=typecast(digest.digest(),'uint8');
end
hash=lower(reshape(dec2hex(raw,2).',1,[]));
end
function value=uniqueID()
if ispc, value=char(System.Guid.NewGuid().ToString());
else, value=char(java.util.UUID.randomUUID()); end
end
function value=canonicalPath(path)
if ispc, value=char(System.IO.Path.GetFullPath(path));
else, value=char(java.io.File(path).getCanonicalPath()); end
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
temporary=[path '.' uniqueID() '.tmp'];
fid=fopen(temporary,'w'); assert(fid>=0,'Control:Write','Cannot write queue state.');
try
    fwrite(fid,unicode2native(jsonencode(value),'UTF-8'),'uint8'); fclose(fid);
    [ok,message]=movefile(temporary,path,'f'); assert(ok,'Control:Rename','%s',message);
catch ME
    if fid>=0, try, fclose(fid); catch, end, end
    rethrow(ME)
end
end

function auth=authorizationContext(queueRoot,isTest)
if isTest
    auth.privateRoot=fullfile(queueRoot,'private');
    auth.authorizedKeys=fullfile(queueRoot,'authorized_keys');
else
    assert(ispc,'Control:Platform','Production worker requires Windows.');
    local=getenv('LOCALAPPDATA'); assert(~isempty(local),'Control:Profile','Missing user local profile.');
    auth.privateRoot=fullfile(local,'LabMeasurementControl','Measurement_B1500_MSO44');
    auth.authorizedKeys=fullfile(getenv('PROGRAMDATA'),'ssh','administrators_authorized_keys');
end
auth.isTest=isTest;
if ~isfolder(auth.privateRoot), mkdir(auth.privateRoot); end
if ispc && ~isTest
    % Narrow ONLY our new private cache; existing project/share/system ACLs stay intact.
    identity=System.Security.Principal.WindowsIdentity.GetCurrent();
    sid=char(identity.User.Value); identity.Dispose();
    args=sprintf('"%s" /inheritance:r /grant:r "*%s:(OI)(CI)F" "*S-1-5-18:(OI)(CI)F"', ...
        auth.privateRoot,sid);
    [code,out]=runWindowsProgram(fullfile(getenv('WINDIR'),'System32','icacls.exe'),args,[]);
    assert(code==0,'Control:PrivateACL','Cannot secure private ledger: %s',out);
end
for name={'claims','verification','probes'}
    folder=fullfile(auth.privateRoot,name{1}); if ~isfolder(folder), mkdir(folder); end
end
trustedSigners(auth); % Fail before accepting jobs if the existing trusted-key source is unavailable.
end
function lines=trustedSigners(auth)
assert(isfile(auth.authorizedKeys),'Control:TrustedKeys','Existing protected OpenSSH authorized keys unavailable.');
rows=splitlines(string(fileread(auth.authorizedKeys))); lines={};
for k=1:numel(rows)
    match=regexp(strtrim(char(rows(k))), ...
        '^((?:ssh-ed25519|ssh-rsa|ecdsa-sha2-[A-Za-z0-9-]+)) ([A-Za-z0-9+/=]+)(?:\s.*)?$', ...
        'tokens','once');
    if ~isempty(match), lines{end+1}=sprintf('lab-controller %s %s\n',match{1},match{2}); end %#ok<AGROW>
end
assert(~isempty(lines),'Control:TrustedKeys','No supported pre-existing authorized key found.');
end
function verifySignature(payload,signature,auth)
folder=fullfile(auth.privateRoot,'verification',uniqueID()); mkdir(folder);
cleanup=onCleanup(@()rmdir(folder,'s')); %#ok<NASGU>
body=fullfile(folder,'body.json'); sig=fullfile(folder,'body.sig'); signers=fullfile(folder,'allowed_signers');
writeBytes(body,payload); writeBytes(sig,signature);
lines=trustedSigners(auth); writeBytes(signers,unicode2native([lines{:}],'UTF-8'));
if ispc
    executable=fullfile(getenv('WINDIR'),'System32','OpenSSH','ssh-keygen.exe');
    args=sprintf('-Y verify -f "%s" -I lab-controller -n lab-control-v1 -s "%s"',signers,sig);
    [code,out]=runWindowsProgram(executable,args,payload);
else
    [code,out]=system(sprintf('ssh-keygen -Y verify -f "%s" -I lab-controller -n lab-control-v1 -s "%s" < "%s" 2>&1', ...
        signers,sig,body));
end
assert(code==0,'Control:Signature','Request signature rejected: %s',out);
end
function claimPrivate(auth,id,payload)
path=fullfile(auth.privateRoot,'claims',[id '.json']);
if ispc
    try
        stream=System.IO.File.Open(path,System.IO.FileMode.CreateNew, ...
            System.IO.FileAccess.Write,System.IO.FileShare.None);
    catch
        error('Control:Replay','Private claim already exists or cannot be reserved; never repeat this ID.');
    end
    cleanup=onCleanup(@()stream.Dispose()); %#ok<NASGU>
    stream.Write(payload,0,numel(payload)); stream.Flush();
else
    created=java.io.File(path).createNewFile();
    assert(created,'Control:Replay','Private claim already exists; request must never repeat.');
    writeBytes(path,payload);
end
end
function [code,out]=runWindowsProgram(executable,args,input)
process=System.Diagnostics.Process(); info=System.Diagnostics.ProcessStartInfo();
info.FileName=executable; info.Arguments=args; info.UseShellExecute=false;
info.CreateNoWindow=true; info.RedirectStandardOutput=true; info.RedirectStandardError=true;
info.RedirectStandardInput=true; process.StartInfo=info;
cleanup=onCleanup(@()finishProcess(process)); %#ok<NASGU>
assert(process.Start(),'Control:ChildStart','Could not start local verification utility.');
if ~isempty(input)
    writing=process.StandardInput.BaseStream.WriteAsync(input,0,numel(input));
    assert(writing.Wait(5000),'Control:VerifierTimeout','Signature input pipe timed out.');
end
process.StandardInput.Close();
assert(process.WaitForExit(15000),'Control:VerifierTimeout','Local verification utility timed out.');
code=double(process.ExitCode);
out=[char(process.StandardOutput.ReadToEnd()) char(process.StandardError.ReadToEnd())];
end
function finishProcess(process)
try, if ~process.HasExited, process.Kill(); end, catch, end
process.Dispose(); % Only the owned short-lived verifier/ACL utility, never MATLAB/sshd/instruments.
end
