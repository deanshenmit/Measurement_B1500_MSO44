classdef ParamList
    % ParamList: Static utility to copy a TestMode's default param tree as MATLAB code.
    %{
    ROLE IN THE PROJECT
      Authoring helper. When you start a new experiment in main_exp.m you
      need to fill in `testOverrides` with the parameter struct the chosen
      TestMode expects. That struct is huge and nested. ParamList scrapes
      `<TestMode>.default_param_list()`, walks the result, and emits a
      paste-ready MATLAB block of `testOverrides.<path>.self = struct(...)`
      assignments (already converted to scientific notation where useful).

    PRIMARY ENTRY POINT
      Utils.ParamList.copyDefaultsFrom(modeIdentifier)
        modeIdentifier - integer index from Utils.ModeList.show() OR the
                         class short name (case-insensitive), e.g.
                         'PulseTrainSUSD' or 'IVSweep'.
      Side effects:
        - Prints generated code to the Command Window.
        - Copies the same code to the system clipboard.

    HOW IT WALKS THE TREE
      For each field of the defaults struct:
        - 'global' at root              -> testOverrides.global = struct(...)
        - 'self' at any depth           -> testOverrides.<mode>.<path>.self
                                                                  = struct(...)
        - any other struct field        -> recurse, accumulating path
      Non-struct fields are ignored at the recursion step.

    NUMERIC FORMATTING
      formatNumber chooses scientific notation for |x|<1e-2 or |x|>=1e3,
      strips trailing zeros, and removes superfluous '+' / leading zeros in
      the exponent (e.g. 1.5e-5 instead of 1.500000e-05). Vectors are
      formatted element-by-element so scientific notation survives.

    LIMITATIONS
      - Only handles char/string, numeric, logical scalars/vectors. Cell
        arrays, complex objects, and >2D matrices fall back to '[]' or
        mat2str (which round-trips but is ugly).
      - Reads only TestModes (hardcoded prefix). Use a different helper if
        you ever need to dump AnlMode defaults.
    %}

    methods (Static, Access = private)
        
        function str = formatNumber(num)
            % Helper to format a single number to scientific notation if appropriate
            if num == 0 || ~isfinite(num)
                str = mat2str(num);
            elseif abs(num) < 1e-2 || abs(num) >= 1e3
                str = sprintf('%e', num);
                % Remove trailing zeros before 'e' (e.g., 1.500000e... -> 1.5e...)
                str = regexprep(str, '0+e', 'e');
                % Remove decimal point if no digits follow it (e.g., 1.e... -> 1e...)
                str = regexprep(str, '\.e', 'e');
                % Format the exponent part: remove '+' and leading zeros (e.g., e-05 -> e-5, e+04 -> e4)
                str = regexprep(str, 'e\+?(-?)0*(\d+)', 'e$1$2');
            else
                str = mat2str(num);
            end
        end

        function str = formatNumeric(val)
            % Helper to format numeric scalars, vectors, and matrices
            if islogical(val)
                str = mat2str(val);
            elseif isempty(val)
                str = '[]';
            elseif isscalar(val)
                str = Utils.ParamList.formatNumber(val);
            elseif isvector(val)
                % Format 1D arrays element by element to preserve scientific notation
                elements = arrayfun(@(x) Utils.ParamList.formatNumber(x), val, 'UniformOutput', false);
                str = ['[', strjoin(elements, ', '), ']'];
            else
                % Fallback for multidimensional matrices
                str = mat2str(val);
            end
        end
        
        function str = structToMatlabCode(s, varName)
            % Internal helper to convert a struct into a 'Utils.ConfigManager.quickStruct' call
            % This assumes your environment has access to the quickStruct utility.
            
            lines = {};
            lines{end+1} = sprintf('%s = struct( ...', varName);
            
            fnames = fieldnames(s);
            for i = 1:numel(fnames)
                fn = fnames{i};
                val = s.(fn);
                
                % Formatting the value based on type
                if ischar(val) || isstring(val)
                    valStr = sprintf('''%s''', val);
                elseif isnumeric(val) || islogical(val)
                    % Call our new custom numeric formatter
                    valStr = Utils.ParamList.formatNumeric(val);
                else
                    valStr = '[]'; % Placeholder for unsupported types
                end
                
                % Handle comma for all but the last line
                if i < numel(fnames)
                    suffix = ', ...';
                else
                    suffix = ' ...';
                end
                
                lines{end+1} = sprintf('    %s = %s%s', fn, valStr, suffix);
            end
            
            lines{end+1} = '    );';
            str = strjoin(lines, newline);
        end
        
        function outputLines = processNode(node, currentPath, selectedMode)
            % Recursively traverse the struct tree; generate code when 'self' or 'global' is encountered.
            outputLines = {};
            fields = fieldnames(node);
            
            for i = 1:numel(fields)
                fieldName = fields{i};
                val = node.(fieldName);
                
                if strcmp(fieldName, 'global') && isempty(currentPath)
                    % Handle 'global' at the root level
                    targetName = 'global';
                    assignmentStr = Utils.ParamList.structToMatlabCode(val, ['testOverrides.', targetName]);
                    outputLines{end+1} = assignmentStr;
                    outputLines{end+1} = ''; % Add spacing
                    
                elseif strcmp(fieldName, 'self')
                    % Handle 'self' node; concatenate targetName based on the accumulated path
                    if isempty(currentPath)
                        targetName = [selectedMode, '.self'];
                    else
                        % Join the current path array with '.'
                        pathStr = strjoin(currentPath, '.');
                        targetName = [selectedMode, '.', pathStr, '.self'];
                    end
                    assignmentStr = Utils.ParamList.structToMatlabCode(val, ['testOverrides.', targetName]);
                    outputLines{end+1} = assignmentStr;
                    outputLines{end+1} = ''; % Add spacing
                    
                elseif isstruct(val)
                    % If it is a normal struct (namespace), recurse deeper
                    newPath = [currentPath, {fieldName}];
                    subLines = Utils.ParamList.processNode(val, newPath, selectedMode);
                    outputLines = [outputLines, subLines]; % Expand and merge the returned lines
                end
            end
        end
        
    end
    
    methods (Static)
        
        function copyDefaultsFrom(selectedMode)
            % 1. Dynamically call the static method to get the data
            [selectedMode, ~] = Utils.ModeList.select(selectedMode);
            try
                className = ['TestModes.', selectedMode];
                % Access the static method via handle or direct call
                fh = str2func([className, '.default_param_list']);
                defaults = fh();
            catch ME
                error('Failed to execute %s.default_param_list: %s', selectedMode, ME.message);
            end
        
            % 2. Initialize the output string buffer
            outputLines = {};
            outputLines{end+1} = '% Auto-generated Override Struct';
            outputLines{end+1} = 'testOverrides = struct();';
            outputLines{end+1} = '';
        
            % 3. Use the recursive method to process all fields
            % Initialize with an empty path {}
            overrideLines = Utils.ParamList.processNode(defaults, {}, selectedMode);
            outputLines = [outputLines, overrideLines];
        
            % 4. Finalize the string
            finalCode = strjoin(outputLines, newline);
        
            % 5. Output and Clipboard
            fprintf('\n--- Generated Code for %s ---\n\n%s\n', selectedMode, finalCode);
            clipboard('copy', finalCode);
            disp('--> Success: Copied to clipboard.');
        end
    end
end