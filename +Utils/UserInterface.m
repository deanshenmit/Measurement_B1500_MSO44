classdef UserInterface
    % UserInterface: Interactive uitree picker for selecting nested data paths.
    %{
    ROLE IN THE PROJECT
      Used by AnlModes.LoadData (and any analysis script that wants to
      hand-pick a subset of a hierarchical dataset). Given a struct or
      struct-array describing a data tree, opens a uifigure with a
      multi-select tree, blocks until the user clicks "Confirm Selection",
      and returns the selected paths as a cell of '/foo/bar/baz' strings.

    PUBLIC API
      paths = Utils.UserInterface.selectDataPaths(dataStruct)
        dataStruct - either:
          (a) a struct array where each element has fields .folder
              (display name) and .data (nested struct), used to render a
              top-level "list of runs"; OR
          (b) a plain nested struct, rendered field-by-field.
          Leaf values are typically strings produced by
          DataLogger.buildSkeletonFromH5 (e.g. "[100x200 DOUBLE]") and are
          appended to the parent node's display text.
        Returns: cell array of '/'-joined path strings (empty if user
                 closes the dialog without confirming).
    %}
    methods (Static)

        function selectedPaths = selectDataPaths(dataStruct)
            % 1. Create the main UI figure window
            fig = uifigure('Name', 'Select Data Nodes to Load', 'Position', [300, 200, 400, 500]);
            
            % 2. Create the tree component (enable multiselect mode)
            t = uitree(fig, 'Position', [20, 60, 360, 420]);
            t.Multiselect = 'on'; 
            
            % 3. Recursively build the tree nodes
            % Start with an empty root path and pass the UI tree and data
            Utils.UserInterface.buildTree(t, dataStruct, '');
            
            % 4. Add the confirmation button
            btn = uibutton(fig, 'Position', [150, 15, 100, 30], 'Text', 'Confirm Selection');
            
            % Initialize the return variable
            selectedPaths = {};
            
            % Set the button callback function
            btn.ButtonPushedFcn = @(btn, event) confirmSelection();
            
            % 5. Suspend main execution and wait for user interaction
            uiwait(fig);

            function confirmSelection()
                nodes = t.SelectedNodes;
                for i = 1:length(nodes)
                    % Extract full paths from the NodeData property of selected nodes
                    selectedPaths{end+1} = nodes(i).NodeData; 
                end
                % Resume main execution and close the figure
                uiresume(fig);
                close(fig);
            end
        end
    end

    methods (Static, Access = protected)
        % --- Recursively build the tree ---
        function buildTree(parentUI, nodeData, currentPath)
            if isstruct(nodeData)
                % Handle struct arrays (e.g., the top-level dataStruct array)
                if numel(nodeData) > 1
                    for idx = 1:numel(nodeData)
                        % Extract folder name to use as the node text
                        nodeName = nodeData(idx).folder;
                        newPath = [currentPath, '/', nodeName];
                        
                        % Create UI node and store the full path in NodeData
                        n = uitreenode(parentUI, 'Text', nodeName, 'NodeData', newPath);
                        
                        % Recurse into the next level (the .data field)
                        Utils.UserInterface.buildTree(n, nodeData(idx).data, newPath);
                    end
                else
                    % Handle standard nested structs
                    fnames = fieldnames(nodeData);
                    for idx = 1:length(fnames)
                        f = fnames{idx};
                        newPath = [currentPath, '/', f];
                        
                        % Create UI node and store the full path in NodeData
                        n = uitreenode(parentUI, 'Text', f, 'NodeData', newPath);
                        Utils.UserInterface.buildTree(n, nodeData.(f), newPath);
                    end
                end
            else
                % Handle terminal leaf nodes (string data, e.g., "[100x200 DOUBLE]")
                % Append the size/type info directly to the parent node's display text
                parentUI.Text = [parentUI.Text, '    ', char(nodeData)];
                
                % Optional: Change the icon to indicate it is a data leaf
                % parentUI.Icon = 'file_data.gif'; 
            end
        end
    end
end