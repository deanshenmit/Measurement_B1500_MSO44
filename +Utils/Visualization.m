classdef Visualization
    % Visualization: Offline plotting helpers; reuses each mode's static plotResults.
    %{
    ROLE IN THE PROJECT
      Single-shot plotting from saved data (e.g. opening a finished
      MeasurementData.mat in MATLAB and re-rendering a publication-quality
      figure). It bypasses the live monitor that DataLogger maintains
      during a run and instead reuses the EXACT same `<mode>.plotResults`
      static method, on a fresh figure with a unified theme.

    PUBLIC API
      figHandle = Utils.Visualization.show(data [, modeClassName])
        data           - struct or ConfigManager passed to plotResults.
                         If `data.ClassName` is set, it is used as the
                         default modeClassName.
        modeClassName  - 'TestModes.IVSweep' (or 'AnlModes.LoadData', etc.)
        Returns figure handle. Crashes if modeClassName is missing AND
        data has no ClassName field.
      Utils.Visualization.applyTheme(figHandle)
        Centers an 800x600 window, sets all axes to FontSize=24, Arial,
        LineWidth=3, box on. Used internally by show().
      [c, d] = Utils.Visualization.getSmartBounds(a, b)
        Round outer axis limits for a,b based on the order-of-magnitude
        of (b-a). Guarantees c<=min(a,b), d>=max(a,b), gridded to a
        2-significant-figure granularity. Useful from inside plotResults.
    %}
    methods (Static)
        
        function figHandle = show(data, modeClassName)
            % SHOW Static method for Offline / Final plotting.
            % Reuses the EXACT SAME plotResults method from the class.

            if nargin < 2
                try
                    modeClassName = data.ClassName;
                catch
                    error('Visualization:MissingClassName', 'Class name is not found.');
                end
            end
            
            figHandle = figure('Name', modeClassName, 'Color', 'w');
            ax = axes(figHandle);
            
            % Call the static plotting method
            plotFcn = str2func([modeClassName, '.plotResults']);
            plotFcn(ax, data);
            
            % Apply the theme
            Utils.Visualization.applyTheme(figHandle);
        end
        
        function applyTheme(figHandle)
            % APPLYTHEME Unifies fonts, grids, and line widths.

            screenSize = get(0, 'ScreenSize'); 
            scrW = screenSize(3);
            scrH = screenSize(4);
            targetW = 800; 
            targetH = 600;
            left = (scrW - targetW) / 2;
            bottom = (scrH - targetH) / 2;
            set(figHandle, 'Units', 'pixels'); 
            set(figHandle, 'Position', [left, bottom, targetW, targetH]);

            allAxes = findall(figHandle, 'Type', 'axes');
            for i = 1:length(allAxes)
                ax = allAxes(i);
                set(ax, 'FontSize', 24, 'FontName', 'Arial', 'LineWidth', 3);
                % grid(ax, 'on'); 
                box(ax, 'on');
            end
        end

        function [c, d] = getSmartBounds(a, b)
        % GETSMARTBOUNDS Calculates outer bounds based on the granularity of the difference.
        %
        %   Inputs:
        %       a, b: Any two numeric values.
        %
        %   Outputs:
        %       c: The largest multiple of g strictly less than min(a,b).
        %       d: The smallest multiple of g strictly greater than max(a,b).
        
            % 1. Determine the range
            % Ensure val_min is the smaller value and val_max is the larger value
            val_min = min(a, b);
            val_max = max(a, b);
        
            % 2. Calculate the difference (s)
            raw_diff = val_max - val_min;
            
            % Handle the edge case where a == b (avoid log10(0) error)
            if raw_diff == 0
                % If values are equal, assume a small default difference based on the value magnitude
                if val_min == 0
                    raw_diff = 1; 
                else
                    raw_diff = abs(val_min) * 0.1;
                end
            end
        
            % Round the difference to 2 significant figures as requested
            s = round(raw_diff, 2, 'significant');
        
            % 3. Calculate the granularity (g)
            % Logic:
            %   log10(s) gives the order of magnitude.
            %   floor(log10(s)) gives the power of the most significant digit.
            %   The second significant digit is one order of magnitude lower.
            %   Formula: 10^(floor(log10(s)) - 1)
            
            order_of_magnitude = floor(log10(s));
            g = 10 ^ (order_of_magnitude - 1);
        
            % 4. Calculate boundaries c and d
        
            c = floor(val_min / g) * g;
            d = ceil(val_max / g) * g;
        
        end
    end
end

