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
        Centers a1200x800 window, sets all axes to FontSize=16, Arial,
        LineWidth=1, white background and readable title/subtitle/legend sizes.
        Box on. Used internally by show() and live monitors.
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
            targetW = 1200;
            targetH = 800;
            left = (scrW - targetW) / 2;
            bottom = (scrH - targetH) / 2;
            set(figHandle, 'Units', 'pixels'); 
            set(figHandle, 'Position', [left, bottom, targetW, targetH]);

            set(figHandle,'Color','w');
            allAxes = findall(figHandle, 'Type', 'axes');
            for i = 1:length(allAxes)
                ax = allAxes(i);
                set(ax, 'FontSize', 16, 'FontName', 'Arial', 'LineWidth', 1, ...
                    'Color','w','XColor',[.15 .15 .15],'GridColor',[.6 .6 .6]);
                % grid(ax, 'on'); 
                box(ax, 'on');
                set(ax.Title,'Color',[.1 .1 .1],'FontSize',18);
                set(ax.Subtitle,'Color',[.2 .2 .2],'FontSize',13);
                set(ax.XLabel,'Color',[.15 .15 .15],'FontSize',16);
                if numel(ax.YAxis)==1, ax.YColor=[.15 .15 .15]; end
            end
            legends=findall(figHandle,'Type','legend');
            set(legends,'Color','w','TextColor',[.1 .1 .1],'FontSize',12);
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

