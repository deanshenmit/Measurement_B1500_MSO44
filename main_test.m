% main_test.m — Remote MATLAB connectivity smoke test.
%{
ROLE IN THE PROJECT
  Diagnostic-only script invoked manually (or by `bash scripts/run-remote.sh
  main_test.m`) to verify that:
    1. MATLAB starts on the remote Windows workstation.
    2. The shared Data/ folder is mounted and writable.
    3. Plot saving works (writes Data/test_result.png).
  No hardware is touched, no TestMode/AnlMode is involved, no DataLogger
  is created. Use this as a baseline before debugging real measurements.

  Edit at will when probing other remote-environment quirks (e.g. testing
  toolbox availability, GPU presence, drive permissions).
%}

fprintf('main_test: starting remote MATLAB probe.\n');
fprintf('main_test: working directory: %s\n', pwd);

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
fprintf('main_test: success.\n');
