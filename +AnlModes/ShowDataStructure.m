classdef ShowDataStructure < AnlModes.PrepareMode
    % Load data from specific runs and testmode path, to memory or save in folder.
    %{
    PHYSICAL/LOGICAL ROLE
      Inspector for the on-disk data tree. Reads the .mat file in each
      folder of .global.folderList, builds the H5-derived skeleton
      (Utils.DataLogger.buildSkeletonFromH5) of every top-level variable,
      and pops a uitree picker (Utils.UserInterface.selectDataPaths) so
      the user can choose which leaves to load. The picker's result is
      assigned to base-workspace variable `selectedPathList`, which can
      then be passed straight into LoadData.

    INPUTS
      .global.folderList {{}}    cell of run-folder names (relative to
                                 obj.Data).
      .global.matFileName 'auto'  'auto', 'MeasurementData.mat', or
                                  'ProcessedData.mat'. Auto accepts both
                                  experiment and analysis output folders.
      obj.Data           <root>  data directory root (auto-set as for
                                 LoadData).

    OUTPUT
      obj.Data           [unchanged]  ShowDataStructure does not modify
                                      Data; it only assigns
                                      `selectedPathList` to base
                                      workspace and prints the chosen
                                      paths.

    USAGE
      Typical analysis flow:
        1. ShowDataStructure picks paths interactively → assigns
           selectedPathList.
        2. Operator copies that list into anlOverrides.global.dataPath
           (or chains it programmatically) and runs LoadData.
        3. Subsequent AnlModes consume obj.Data (already merged).
    %}

     methods (Static)
        function defaults = default_param_list()
            defaults = struct();
            defaults.global = struct( ...
                folderList = {{}}, ...
                matFileName = 'auto' ...
            );
            
        end
    end
    
    methods
        function obj = ShowDataStructure(varargin)
            % CONSTRUCTOR: Handles Configuration Phase.
            % The logic runs once when the object is created.

            obj@AnlModes.PrepareMode(varargin{:});
        end
    end

    methods (Access = protected)
        function runAnl(obj)
            [~,G] = obj.getParam();
            dataDir = obj.Data;
            dataStruct = struct();
            for folderIdx = 1:numel(G.folderList)
                dataStruct(folderIdx).folder = G.folderList{folderIdx};
                dataStruct(folderIdx).data = struct();
                matFileName = AnlModes.PrepareMode.resolveDataMatFile( ...
                    dataDir, G.folderList{folderIdx}, G.matFileName);
                
                allVars = whos('-file', matFileName);

                for varIdx = 1:length(allVars)
                    varName = allVars(varIdx).name;

                    h5TreeInfo = h5info(matFileName, ['/' varName]);

                    skeleton = Utils.DataLogger.buildSkeletonFromH5(h5TreeInfo);
                    dataStruct(folderIdx).data.(varName) = skeleton;
                end
            end
            selectedPathList = Utils.UserInterface.selectDataPaths(dataStruct);
            disp('The paths selected:');
            for i = 1:length(selectedPathList)
                disp(selectedPathList{i});
            end
            assignin('base', 'selectedPathList', selectedPathList);
        end

    end
end
