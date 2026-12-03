classdef ConfigManager < dynamicprops
    % CONFIGMANAGER: The lowest-level container for flat key-value pairs.
    %{
    ROLE IN THE PROJECT
      Leaf node of every Params/Results/Specs tree. Wraps `dynamicprops` so any
      MATLAB struct can be carried as an object with handle semantics (cheap to
      pass around, mutate, snapshot). Every "run" in DataTracker.self is a
      ConfigManager. Results inside a TestMode is a ConfigManager.

    WHEN TO USE
      - You need a flat key-value bag with handle semantics (so callers see
        live updates without explicit returns).
      - You want struct↔object interop. `ConfigManager(myStruct)` builds one
        from a struct; `obj.toStruct()` converts back.
      - You want to snapshot a parameter set without manually copying fields:
        snap = Utils.ConfigManager(); snap.copyFrom(src);

    KEY METHODS
      softAdd(name=val, ...)  - Add ONLY if missing. Use for defaults.
      set(name=val, ...)      - Add or overwrite. Use for live updates.
      remove(propName)        - Delete a property.
      isDefined(propName)     - True if prop exists AND is non-empty.
      copyFrom(srcObj/struct) - Snapshot all fields from source (deep set).
      toStruct()              - Plain struct of all dynamic properties.
      [static] merge(target, source) - Backfill missing fields into target;
                                       existing fields in target are preserved.

    SEMANTIC RULES
      - merge() is "defaults wins last": target keeps its values; missing keys
        are filled from source. Used by BaseMode.initParams to layer overrides
        on top of defaults.
      - copyFrom() is "source wins": every source field overwrites target.
        Used to snapshot the live param state into a new ConfigManager so a
        later mutation does not retroactively rewrite history.

    PITFALLS
      - Properties with name 'self' are reserved by DataTracker. Do NOT add a
        ConfigManager property called 'self' if it will live inside a tracker.
      - Numeric values are stored as-is (no copy on read because of handle
        semantics) — if a caller mutates a returned matrix in place they
        mutate the ConfigManager's storage too.
    %}

    methods
        function obj = ConfigManager(inputStruct)
            % Initialize with a struct if provided
            if nargin > 0 && isstruct(inputStruct)
                Utils.ConfigManager.merge(obj, inputStruct);
            end
        end

        function softAdd(obj, varargin)
            % SOFTADD: Adds fields using Name=Value syntax.
            % Existing fields are NOT modified.
            % Usage: obj.softAdd(Temp=25, Unit='C')
            for i = 1:2:length(varargin)
                name = varargin{i}; val = varargin{i+1};
                if ~isprop(obj, name)
                    addprop(obj, name);
                    obj.(name) = val;
                end
            end
        end

        function set(obj, varargin)
            % set: Adds or updates fields using Name=Value syntax.
            % Overwrites existing fields regardless of state.
            % Usage: obj.set(Status='Running', Progress=50)
            for i = 1:2:length(varargin)
                name = varargin{i}; val = varargin{i+1};
                if ~isprop(obj, name), addprop(obj, name); end
                obj.(name) = val;
            end
        end

        function remove(obj, propName)
            p = findprop(obj, propName);
            if ~isempty(p)
                delete(p);
            end
        end

        function isDef = isDefined(obj, propName)
            isDef = isprop(obj, propName) && ~isempty(obj.(propName));
        end

        function copyFrom(obj, sourceObj)
            % COPYFROM: Clones all properties from a source ConfigManager.
            % Used for creating parameter snapshots during run-time.
            if isempty(sourceObj)
                return; 
            end
            if isstruct(sourceObj)
                props = fieldnames(sourceObj);
            else 
                props = properties(sourceObj);
            end
            for i = 1:length(props)
                p = props{i};
                obj.set(p, sourceObj.(p));
            end
        end

        function s = toStruct(obj)
            % Convert this dynamic object back to a plain struct
            props = properties(obj);
            s = struct();
            for i = 1:length(props)
                s.(props{i}) = obj.(props{i});
            end
        end
    end

    methods (Static)
        function target = merge(target, source)
            % MERGE: Backfills missing properties into target from source.
            % Prioritizes existing target values.
            if isempty(source), return; end
            
            if isstruct(source), names = fieldnames(source);
            else, names = properties(source); end
            
            for i = 1:length(names)
                propName = names{i};
                
                % Check existence
                hasProp = (isstruct(target) && isfield(target, propName)) || ...
                          (~isstruct(target) && isprop(target, propName));
                
                if ~hasProp
                    % Add and assign if missing
                    if isa(target, 'dynamicprops'), addprop(target, propName); end
                    target.(propName) = source.(propName);
                % else
                %     % If it exists, we do nothing. 'target' (overrides) wins.
                %     fprintf('  [Config] Default parameter overrided: %s = %s\n', ...
                %         propName, mat2str(value));
                end
            end
        end
    end
end

