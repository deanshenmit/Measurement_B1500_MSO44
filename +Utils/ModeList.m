classdef ModeList
    % ModeList: Static utility to scan, list, and select test/analysis modes by index or name.
    %{
    ROLE IN THE PROJECT
      The "menu" for users and scripts. Lists every concrete (non-abstract)
      class in +TestModes/ or +AnlModes/ as a numbered table; resolves an
      identifier (integer index OR class short name) to the canonical name
      for feval. Used by main_exp.m, main_anl.m, ExpScript, AnlScript, and
      Utils.ParamList.

    PUBLIC API
      Utils.ModeList.show()           - Print TestModes table.
      Utils.ModeList.show('anl')      - Print AnlModes table.
      [name, desc] = Utils.ModeList.select(id [, type])
        id   - integer index (from show()) OR class short name string.
        type - 'test' (default) or 'anl'.
        Returns the SHORT class name (e.g. 'IVSweep') and its one-line
        description. Throws ModeList:NotFound if unmatched.

    SCANNING RULES
      - Reads .m files in +<Type>Modes/, treats each as TestModes.<File>.
      - Skips any class that meta.class.fromName returns empty for
        (broken/unparseable) OR whose `Abstract` attribute is true.
        => CONSEQUENCE: abstract base classes (BaseMode, ActionBaseMode,
           PulseGenerator, *Template, etc.) are intentionally hidden from
           show(). Folder READMEs must list them explicitly.
      - The "description" displayed in the table comes from
        meta.class.fromName(...).Description, which MATLAB parses as the
        first comment line directly after `classdef`.
        => CONSEQUENCE: every concrete mode MUST keep a one-line summary
           on the line immediately after `classdef`. The block comment
           payload (%{ %}) goes AFTER that line, not before.

    DISPLAY DETAILS
      show() emits a clickable hyperlink for each class that opens it in
      MATLAB's editor: <a href="matlab:open TestModes.IVSweep">IVSweep</a>
    %}

    methods (Static, Access = private)
        
        function modeList = scanInternal(type)
            % SCANINTERNAL Scans the directory for valid Mode classes.
            % Returns a structure array with fields: Name, ShortName, Description.
            
            % 1. Determine the path to the '+TestModes' folder
            % Get the full path of this file (ModeList.m)
            thisFilePath = mfilename('fullpath'); 
            
            % Get the folder containing this file
            [currentFolder, ~, ~] = fileparts(thisFilePath);
            
            % Go up one level (Parent Folder)
            [parentFolder, ~, ~] = fileparts(currentFolder);
            
            % Construct path to the package folder
            if type == "test"
                ModesName = 'TestModes';
            elseif type == "anl"
                ModesName = 'AnlModes';
            else
                error('ModeList:PathNotFound', ...
                    'Could not find the folder. Ensure the folder exists one level up.');
            end
            targetPath = fullfile(parentFolder, sprintf('+%s', ModesName));

            % 2. Get all .m files in that folder
            files = dir(fullfile(targetPath, '*.m'));
            
            modeList = struct('Name', {}, 'ShortName', {}, 'Description', {});
            
            % 3. Iterate and Extract Metadata
            for i = 1:length(files)
                [~, fileName] = fileparts(files(i).name);
                
                % IMPORTANT: Since the folder starts with '+', it is a MATLAB Package.
                % The class name is "TestModes.ClassName", not just "ClassName".
                fullClassName = [ModesName '.' fileName];
                
                % Get MetaClass object
                mc = meta.class.fromName(fullClassName);
                
                % Skip if not a valid class or if it's Abstract (Template)
                if isempty(mc) || mc.Abstract
                    continue;
                end
                
                % Clean up the description
                % Remove the class name from the description if it repeats
                % e.g., "MyMode - A test mode" becomes "A test mode"
                rawDesc = mc.Description;
                if isempty(rawDesc)
                    cleanDesc = '(No description available)';
                else
                    % Regex: Remove leading words (classname), optional hyphens, and spaces
                    cleanDesc = strtrim(rawDesc);
                end
                
                % Store info
                newEntry.Name = fullClassName;      % e.g., TestModes.MyTest
                newEntry.ShortName = fileName;      % e.g., MyTest
                newEntry.Description = cleanDesc;
                
                modeList(end+1) = newEntry; %#ok<AGROW>
            end
        end
        
    end
    
    methods (Static)
        
        function show(type)
            % SHOW Prints a formatted table of available modes to the Command Window.
            
            if nargin < 1
                type = 'test';
            end

            modes = Utils.ModeList.scanInternal(type);
            
            if isempty(modes)
                fprintf('\n  [!] No valid Modes found.\n\n');
                return;
            end
            
            fprintf('\n  <strong>Available Modes:</strong>\n');
            fprintf('  %s\n', repmat('-', 1, 60));
            fprintf('  | %-4s | %-20s | %-25s \n', 'ID', 'Mode Name', 'Description');
            fprintf('  %s\n', repmat('-', 1, 60));
            
            for i = 1:length(modes)
                % Create a clickable link for the class name
                linkStr = sprintf('<a href="matlab:open %s">%s</a>', ...
                    modes(i).Name, modes(i).ShortName);
                
                fprintf('  | %-4d | %-32s | %s \n', ...
                    i, linkStr, modes(i).Description);
            end
            fprintf('  %s\n\n', repmat('-', 1, 60));
        end
        
        function [className, description] = select(identifier, type)
            % SELECT Retrieves a mode based on Index or Name.
            %
            % Inputs:
            %   identifier - Integer (index from list) OR String (Class Name)
            %
            % Outputs:
            %   fullClassName - The complete package path (TestModes.X)
            %   description   - The description text

            if nargin < 2
                type = 'test';
            end
            
            modes = Utils.ModeList.scanInternal(type);
            
            selectedMode = [];
            
            % Case 1: Input is a Number (Index)
            if isnumeric(identifier)
                if identifier > 0 && identifier <= length(modes)
                    selectedMode = modes(identifier);
                end
                
            % Case 2: Input is a String/Char (Class Name)
            elseif ischar(identifier) || isstring(identifier)     
                % Case-insensitive search
                idx = find(strcmpi({modes.ShortName}, identifier), 1);
                if ~isempty(idx)
                    selectedMode = modes(idx);
                end
            end
            
            % Handle Not Found
            if isempty(selectedMode)
                error('ModeList:NotFound', 'Mode "%s" not found. Run ModeList.show() to see options.', string(identifier));
            end
            
            % Return results
            className = selectedMode.ShortName;
            description = selectedMode.Description;
            
            fprintf('  [Selection] Selected: <strong>%s</strong>\n', selectedMode.ShortName);
            fprintf('  [Info] %s\n', description);
        end
        
    end
end