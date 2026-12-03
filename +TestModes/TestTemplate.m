classdef (Abstract) TestTemplate < TestModes.BaseMode
    % Add description here and remove '(Abstract)' to show in Utils.ModeList.show()
    %{
    ============================================================================
    TEMPLATE — Copy this file when authoring a new generic TestMode
    ============================================================================

    HOW TO USE THIS TEMPLATE
      1. Copy +TestModes/TestTemplate.m to +TestModes/<YourMode>.m.
      2. Rename the class everywhere (file name, classdef line,
         constructor name).
      3. Remove the `(Abstract)` attribute on classdef once your file is
         ready to be selectable from Utils.ModeList.show().
      4. Replace the one-line summary comment under classdef with a
         physical description of YOUR experiment (this line is what
         users will see in the modes table).
      5. Replace this template payload with one describing YOUR
         experiment:
           - PHYSICAL EXPERIMENT: what is being measured and why.
           - INPUTS: what each parameter controls in the real device
             (units, allowable range, gotchas).
           - OUTPUT TREE: shape and physical meaning of fields you write
             into obj.Results / Logger.Results.<path>.self.
           - PLOTS: what plotResults renders.

    WHAT THIS TEMPLATE DEMONSTRATES
      - Multi-level mode nesting: TestTemplate orchestrates two child
        TestModes, Test1 (PulseTrainSUSD, statically referenced) and
        Test2 (any TestMode, dynamically referenced via param name).
      - default_param_list with three layers: .self (local), .global
        (shared globals), and per-child sub-namespaces.
      - In the constructor: deriving new params with softAdd vs
        overwriting with set, instantiating child modes with the SHARED
        Params tree and the parent's getFullPath().
      - In runExp: two patterns for updating a child's parameters from
        the parent loop (direct param tree write vs. update_parameter
        — prefer the latter when the child is an ActionBaseMode).
      - Mid-loop saveData() and updateMonitor() calls.
      - Static plotResults using Utils.Visualization.getSmartBounds for
        clean axis bounds.

    READ ALONGSIDE
      +TestModes/BaseMode.m payload — full SOP for the test-mode contract.
      +TestModes/PulseALWGTemplate.m — variant template for SPGU/ALWG modes.
    %}

    properties
        % Test references
        Test1
        Test2
    end

    methods (Static)
        function defaults = default_param_list()
            % Handles all the default paramters
            defaults = struct();

            % Parameters used only in this test mode
            defaults.self = struct( ...
                param_test_name_2 = 'IVSweep', ...
                param1 = 3, ... % Add unit and description here
                param2 = 0, ... % Add unit and description here
                param3 = 0  ... % Add unit and description here
                );

            % Parameters used in all test modes
            defaults.global = struct( ...
                param1 = 0, ... % Add unit and description here
                param2 = 0, ... % Add unit and description here
                param3 = 0  ... % Add unit and description here
                );

            % Parameters used only in Test1
            defaults.PulseTrainSUSD.self = struct( ...
                param1 = 0, ... % Add unit and description here
                param2 = 0, ... % Add unit and description here
                param3 = 0  ... % Add unit and description here
                );

            % Parameters used only in Test2
            defaults.IVSweep.self = struct( ...
                param1 = 0, ... % Add unit and description here
                param2 = 0, ... % Add unit and description here
                param3 = 0  ... % Add unit and description here
                );
        end
    end

    methods
        function obj = TestTemplate(hardware1, hardware2, overrides, pathArray, logger)
            obj@TestModes.BaseMode(hardware1, hardware2, overrides, pathArray, logger);
            
            % 1. Choose if needs graphs
            obj.NoFig = true;

            % 2. Process parameters
            % For simplification
            [P,G] = obj.getParam();
            
            P.softAdd( ...
                param3 = P.param1 + P.param2, ... 
                ...% It won't take effect if it is already defined before
                param4 = [] ... % Add unit and description here
            );
            % Put unit and description here
            G.set( ...
                param3 = G.param1 + G.param2, ... 
                ... % It is updated even if it is already defined before
                ... % You can also use G.param3 = G.param1 + G.param2;
                param4 = [] ... % Add unit and description here
            );
            

            % 3. Define test references
            % Method 1 to add static test instance references
            % Sometimes skip logger when you don't need any results or plot
            % from this mode
            obj.Test1 = TestModes.PulseTrainSUSD(hardware1, hardware2, ...
                obj.Params, obj.getFullPath());
            % Method 2 to add dynamic test instance references
            % Add description here
            testName2 = ['TestModes.', obj.Params.param_test_name_2];
            obj.Test2 = feval(testName2, hardware1, hardware2, ...
                obj.Params, obj.getFullPath(), logger);

        end
    end

    methods (Access = protected)
        function runExp(obj)
            % Run Experiment
            % For simplification, P is parameter specially for this test
            % mode, and G is global parameter for all test modes.
            [P,G] = obj.getParam();

            for i = 1:P.param1
                % Method 1 to update parameters from other test modes
                obj.getParam('PulseTrainSUSD').param1 = i;
                % Method 2 to update parameters from other test modes 
                % (ActionBaseMode) Sometime you need to have to use method 
                % 2 to make the change of obj.Params take effect. 
                % It is recommended.
                obj.Test1.update_parameter(param1 = i);
                % for P and G, it is simple
                G.param1 = i;

                obj.Test1.run();
                % When running test modes with logger passed in generation,
                % results are automatically stored in logger.
                obj.Test2.run();

                % Sometimes record intermediate results
                obj.saveData();
                obj.updateMonitor();
            end

            % Store results using set() function
            obj.Results.set( ...
                x = G.param1, ...
                y = P.param1 ...
            );
        end

    end

    methods (Static)
        function plotResults(ax, results)
            % plotResults visualizes the measurement.
            % Only run when obj.NoFig is false.
            if ~isempty(results)
                plot(ax, results.x, results.y);
                % There is a helper function for xlim and ylim
                ylim(Utils.Visualization.getSmartBounds(min(results.y), ...
                    max(results.y)));
            end
        end
    end

end