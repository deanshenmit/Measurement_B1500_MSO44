classdef PrepareMode < AnlModes.BaseMode
    % PREPAREMODE Abstract marker class for data-preparation analysis modes (LoadData, ShowDataStructure).
    %{
    PURPOSE
      Empty marker subclass of AnlModes.BaseMode. AnlModes.BaseMode.run()
      uses `isa(obj, 'AnlModes.PrepareMode')` to decide whether a mode
      should receive a raw data path directly:

        if (ischar(obj.Data) || isstring(obj.Data)) && ~isa(obj, 'AnlModes.PrepareMode')
            loader = AnlModes.LoadData(obj.Specs, fullPath, obj.Logger, obj.Data);
            loader.run();
            obj.Data = loader.Data;
        end

      In other words:
        - Subclasses of PrepareMode handle/produce raw data themselves.
          They take a string path; their runAnl() reads files and writes
          a loaded data structure into obj.Data and/or obj.Results.
        - Non-PrepareMode AnlModes are GIVEN data already loaded in
          obj.Data via the constructor argument.

    DATA FILE RESOLUTION
      Use resolveDataMatFile(dataDir, folderName, matFileName) when reading
      a folder under the analysis data root. With matFileName='auto' it
      accepts both experiment outputs (`MeasurementData.mat`) and analysis
      outputs (`ProcessedData.mat`). If both exist, Analysis_* folders
      prefer `ProcessedData.mat`; all other folders prefer
      `MeasurementData.mat`.

    AUTHORING NOTE
      You almost never want to subclass PrepareMode. The two existing
      subclasses (LoadData, ShowDataStructure) cover the common cases.
      Subclass it ONLY if you are writing a new "load this raw output"
      utility — e.g. importing data from a foreign file format.

    EXISTING SUBCLASSES
      AnlModes.LoadData          merge data from selected paths into a struct
      AnlModes.ShowDataStructure dump the .mat tree shape for inspection
    %}

    methods (Static)
        function matFile = resolveDataMatFile(dataDir, folderName, matFileName)
            if nargin < 3 || isempty(matFileName)
                matFileName = 'auto';
            end

            dataDir = char(dataDir);
            folderName = char(folderName);
            matFileName = char(matFileName);
            folderPath = fullfile(dataDir, folderName);

            if ~strcmpi(matFileName, 'auto')
                [~, ~, ext] = fileparts(matFileName);
                if isempty(ext)
                    matFileName = [matFileName, '.mat'];
                end
                matFile = fullfile(folderPath, matFileName);
                assert(isfile(matFile), 'PrepareMode:DataFileNotFound', ...
                    'File not found: %s', matFile);
                return;
            end

            measurementFile = fullfile(folderPath, 'MeasurementData.mat');
            processedFile = fullfile(folderPath, 'ProcessedData.mat');
            hasMeasurement = isfile(measurementFile);
            hasProcessed = isfile(processedFile);

            assert(hasMeasurement || hasProcessed, ...
                'PrepareMode:DataFileNotFound', ...
                ['No MeasurementData.mat or ProcessedData.mat found in ', ...
                 'folder: %s'], folderPath);

            folderParts = regexp(strrep(folderName, '\', '/'), '/', 'split');
            leafFolder = folderParts{end};
            if hasMeasurement && hasProcessed
                if startsWith(leafFolder, 'Analysis_')
                    matFile = processedFile;
                else
                    matFile = measurementFile;
                end
            elseif hasProcessed
                matFile = processedFile;
            else
                matFile = measurementFile;
            end
        end
    end
end
