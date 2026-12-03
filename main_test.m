% main_test.m — Remote MATLAB connectivity smoke test.
%{
ROLE IN THE PROJECT
  Diagnostic-only script invoked manually or over verified-key SSH:
    bash scripts/run-remote.sh --no-sync main_test.m
  To run a locally edited diagnostic without a Git commit/deploy:
    bash scripts/run-remote.sh --probe main_test.m
  See README.md and local scripts/README.md. Verifies that:
    1. MATLAB starts on the remote Windows workstation.
    2. The shared Data/ folder is mounted and writable.
    3. Plot/MAT saving works (Data/test_result.png and test_result.mat).
  No hardware is touched, no TestMode/AnlMode is involved, no DataLogger
  is created. Use this as a baseline before debugging real measurements.

  --probe uploads ONLY this script under remote Data/RemoteControl/Probes
  with a unique entry name (avoids shadowing by an old project script);
  project dependencies use the already deployed Git revision. It does not copy
  the local code tree or credentials. Remote/local CLI logs are saved by the
  helper, which also refreshes the local catalog after success or MATLAB error.
  This diagnostic and the helper logs do not create measurement catalog rows.
  Edit for instrument-free checks such as ver, which, or offline validation;
  use fprintf/assert/error for batch-visible output, save files under Data/,
  and avoid input, dialogs, clipboard, or unreviewed instrument connections.
%}

fprintf('main_test: starting remote MATLAB probe.\n');
fprintf('main_test: working directory: %s\n', pwd);
fprintf('main_test: MATLAB version: %s\n', version);

dataDir = fullfile(pwd, 'Data');
if ~exist(dataDir, 'dir')
    fprintf('main_test: Data directory not found; creating: %s\n', dataDir);
    mkdir(dataDir);
end

if exist(dataDir, 'dir') ~= 7
    error('main_test:DataDirectoryUnavailable', ...
        'Unable to access remote Data directory: %s', dataDir);
end

fprintf('main_test: Data directory is accessible: %s\n', dataDir);

x = linspace(0, 2*pi, 400);
y = sin(x);

fig = figure('Visible', 'off');
plot(x, y, 'LineWidth', 1.5);
grid on;
xlabel('x');
ylabel('sin(x)');
title('Remote MATLAB pipeline test');

outputPath = fullfile(dataDir, 'test_result.png');
exportgraphics(fig, outputPath, 'Resolution', 150);
close(fig);

if exist(outputPath, 'file') ~= 2
    error('main_test:OutputMissing', ...
        'Expected output was not created: %s', outputPath);
end

fileInfo = dir(outputPath);
fprintf('main_test: saved PNG: %s\n', outputPath);
fprintf('main_test: output size: %d bytes\n', fileInfo.bytes);
probe = struct('matlab_version', version, 'platform', computer, ...
    'project_path', pwd, 'timestamp', char(datetime('now')));
matPath = fullfile(dataDir, 'test_result.mat');
save(matPath, 'x', 'y', 'probe');
assert(exist(matPath, 'file') == 2, 'main_test:MATOutputMissing', ...
    'Expected MAT diagnostic output was not created.');
fprintf('main_test: saved MAT: %s\n', matPath);
fprintf('main_test: success.\n');
