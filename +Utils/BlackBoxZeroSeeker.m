classdef BlackBoxZeroSeeker < handle
    % BLACKBOXZEROSEEKER Closed-loop controller that drives an unknown plant's output to zero.
    %{
    ROLE IN THE PROJECT
      Generic feedback solver used inside any TestMode that needs to
      "find the input x that makes the measured y stay near zero", e.g.
      finding the gate voltage that nulls a transistor current, or
      tuning a pulse parameter until the device output stops drifting.
      The plant is treated as a pure black box: only the local gain is
      estimated online from successive (x,y) pairs.

    USAGE PATTERN
      seeker = Utils.BlackBoxZeroSeeker(start, lo, hi, blockSize, ...
                                         threshold, yLimit, maxSteps, ...
                                         'PI' or 'MPC', controlParams, ...
                                         gainDefault, targetLength);
      while ~done
          y = measure(seeker.CurrentX);          % apply x, sample y[1..M]
          [x_next, done, x_final, y_pred, T] = seeker.step(y);
          % seeker has updated CurrentX = x_next.
      end
      % x_final is the converged input.

    CONSTRUCTOR ARGUMENTS
      start_point      initial x
      lower_bound,
      upper_bound      hard saturation on x
      block_size  M    inputs per measurement block (used for downsampling
                       in feature extraction; typical 10-100)
      threshold        |y_feature| <= threshold  is "close to zero"
      y_limit          physical sensor range (default Inf)
      max_steps        hard cap on iterations (default 50)
      control_type     'PI' (default) or 'MPC'
      control_params   PI: [Kp, Ki]; MPC: scalar lambda. Defaults are
                       Kp=Ki=0.5, lambda = 10*(MinGain)^2.
      gain_default     initial dy/dx estimate (default 1.0). Sign of this
                       value pins PlantDirection — set negative if you
                       know the plant is inverting.
      target_length    minimum extrapolated "time" the output must stay
                       inside threshold to declare convergence.

    step() OUTPUTS
      next_x            x to apply next (already saturated to bounds and
                        to the trust region).
      is_done           true once converged or max_steps hit.
      target_x0         the x that achieved convergence (NaN until done).
      predicted_y_seq   model-predicted y trajectory at next_x; useful as
                        a live overlay on the operator plot.
      max_valid_length  extrapolated runtime within threshold given the
                        local linear fit (NaN if the trend never crosses
                        +/-threshold). Used as the convergence test.

    INTERNAL FEATURE EXTRACTION
      For each block, robustfit(t, y) on a downsampled vector gives a
      slope/intercept. y_feature is the fitted value at the END of the
      block (so transient settling is discounted). This is far more
      stable than mean(y) when the plant is still drifting.

    CONTROL LAWS
      PI (velocity form):
        delta_x = (Kp/|g|)*delta_e + (Ki/|g|)*e   * PlantDirection
        Auto-scaled by |EstimatedGain| so Kp/Ki are unit-free.
      MPC (1-step receding horizon):
        delta_x = -g*y / (g^2 + lambda)
        Closed-form solution to argmin (y + g*delta_x)^2 + lambda*delta_x^2.

    TRUST REGION
      Per-step delta_x is clamped to MaxStepSize, which itself is updated
      each iteration to ~ (rms(y)/|g|)*2. The first iteration uses 10% of
      MaxStepSize for safety.

    CONVERGENCE
      is_done = true when ALL of:
        |y_feature| <= threshold
        AND tail of the block stays within threshold >=80% of the time
            (checkPhysicalConvergence)
        AND iteration > 3
        AND max_valid_length > target_length
      OR iteration >= max_steps.

    LastStep records natural convergence separately from max_steps, with
    iteration, residual feature, physical check, length, gain and used/next input.
    These diagnostics leave the feedback law unchanged.

    refresh_step_limit()  resets Iteration so the trust region opens up
                          again — call between distinct experiment phases
                          if you reuse the same seeker.
    %}

    properties (Access = public)
        UpperBound      % Maximum allowed x
        LowerBound      % Minimum allowed x
        BlockSize       % M: Number of repeated x inputs per block
        Threshold       % Target steady-state absolute y limit
        YLimit          % Absolute physical limit of the y output sensor
        MaxStepSize     % Trust Region: Max change in x per block
        MaxSteps        % Maximum allowed iterations to prevent dead loops
        LastStep = struct() % Read-only-by-contract diagnostics: converged vs iteration limit
        PlantDirection  % Fixed sign of the system gain (1 for positive, -1 for negative)
        
        % --- New Control Parameters ---
        ControlType     % String: 'PI' or 'MPC' (Default: 'PI')
        Kp              % Proportional Gain for PI
        Ki              % Integral Gain for PI
        MPCPenalty      % Move Suppression parameter for MPC (Lambda)
    end
    
    properties (Access = private)
        CurrentX        % The current x being applied
        Iteration       % Number of blocks processed
        
        % --- Controller State Variables ---
        LastError       % For Velocity-form PI
        TargetLength    % Target max valid length
        PrevX           % For gradient estimation
        PrevYFeature    % For gradient estimation
        EstimatedGain   % Exponentially smoothed dy/dx local gain
        MinGain         % Minimal gain allowed to avoid dividing by zero
    end
    
    methods
        function obj = BlackBoxZeroSeeker(start_point, lower_bound, ...
                upper_bound, block_size, threshold, y_limit, max_steps, ...
                control_type, control_params, gain_default, target_length)
            % CONSTRUCTOR
            % Note: lambda and theta_start are kept in signature for backward 
            % compatibility but are no longer used by the new algorithms.
            
            obj.CurrentX = start_point;
            obj.LowerBound = lower_bound;
            obj.UpperBound = upper_bound;
            obj.BlockSize = block_size;
            obj.Threshold = threshold;
            
            if nargin < 6 || isempty(y_limit)
                obj.YLimit = inf;
            else
                obj.YLimit = y_limit;
            end

            if nargin < 7 || isempty(max_steps)
                obj.MaxSteps = 50;
            else
                obj.MaxSteps = max_steps;
            end
            
            if nargin < 8 || isempty(control_type)
                obj.ControlType = 'PI'; % Default to PI control
            else
                if ismember(control_type, {'PI','MPC'})
                    obj.ControlType = control_type;
                else
                    error('BlackBoxZeroSeeker:ControlTypeError', 'Unknown control type: %s', control_type);
                end
            end

            if nargin < 10 || isempty(gain_default)
                obj.EstimatedGain = 1.0;    % Start with a nominal positive gain
            else
                obj.EstimatedGain = gain_default;
            end

            if nargin < 11 || isempty(target_length)
                obj.TargetLength = 1e3;
            else
                obj.TargetLength = target_length;
            end

            obj.PlantDirection = sign(obj.EstimatedGain);
            obj.MinGain = obj.EstimatedGain / 1e3;

            if nargin < 9 || isempty(control_params)
                % Initialize New Control Parameters
                obj.Kp = 0.5;               % Default baseline P gain
                obj.Ki = 0.5;               % Default baseline I gain
                obj.MPCPenalty = 10 * obj.MinGain ^ 2;       % Default MPC move penalty          
            else
                if isscalar(control_params)
                    obj.MPCPenalty = control_params;
                elseif numel(control_params) == 2
                    obj.Kp = control_params(1);  
                    obj.Ki = control_params(2); 
                end
            end
            
            obj.MaxStepSize = (upper_bound - lower_bound) / obj.MaxSteps; 
            
            % Initialize State Variables
            obj.Iteration = 0;
            obj.LastError = NaN;
            obj.PrevX = NaN;
            obj.PrevYFeature = NaN;
            
        end
        
        function [next_x, is_done, target_x0, predicted_y_seq, max_valid_length] = step(obj, y_sequence, y_limit)
            % STEP: Main execution loop
            
            if nargin == 3 && ~isempty(y_limit)
                obj.YLimit = y_limit;
            end
            
            % =========================================================
            % PART 1: Feature Extraction
            % =========================================================
            [y_feature, max_valid_length] = obj.extractFeature(y_sequence);
            
            % Update iteration state
            obj.Iteration = obj.Iteration + 1;
            
            % =========================================================
            % PART 2: Strict Physical Check & Control Law
            % =========================================================
            is_physically_close = obj.checkPhysicalConvergence(y_sequence);
            
            % Update local system gradient (dy/dx) dynamically
            x_curr = obj.CurrentX;
            obj.updateLocalGain(x_curr, y_feature);
            
            % Execute selected control algorithm
            if strcmpi(obj.ControlType, 'MPC')
                delta_x = obj.computeMPC(y_feature);
                fprintf('Step %d [MPC]: y = %.4f, dy/dx = %.4e\n', obj.Iteration, y_feature, obj.EstimatedGain);
            elseif strcmpi(obj.ControlType, 'PI')
                delta_x = obj.computePI(y_feature);
                fprintf('Step %d [PI]: y = %.4f, dy/dx = %.4e\n', obj.Iteration, y_feature, obj.EstimatedGain);
            end
            
            % Apply trust-region saturation
            if obj.Iteration <= 1
                active_limit = obj.MaxStepSize * 0.1; 
            else
                equivalent_x_limit = (rms(y_sequence) / abs(obj.EstimatedGain)) * 2;
                raw_max_step = min(equivalent_x_limit, obj.MaxStepSize);
                obj.MaxStepSize = 0.8 * obj.MaxStepSize + 0.2 * raw_max_step;
                
                active_limit = obj.MaxStepSize;
            end

            delta_x = max(min(delta_x, active_limit), -active_limit);
            if abs(delta_x) == active_limit
                fprintf('Step %d capped by max step size: %.4f\n', obj.Iteration, active_limit);
            end
            
            next_x_unbounded = x_curr + delta_x;
            next_x = max(min(next_x_unbounded, obj.UpperBound), obj.LowerBound);
            if next_x == obj.UpperBound || next_x == obj.LowerBound
                fprintf('Step %d capped by limit: %.4f\n', obj.Iteration, next_x);
            end
            
            % =========================================================
            % PART 3: Termination Logic
            % =========================================================
            is_done = false;
            target_x0 = NaN;
            
            % Condition A: Natural Convergence
            if abs(y_feature) <= obj.Threshold && is_physically_close && ...
                obj.Iteration > 3 && ~isnan(max_valid_length) && ...
                max_valid_length > obj.TargetLength
                is_done = true;
                target_x0 = x_curr;
                next_x = target_x0;
                
            % Condition B: Max Iterations Hit
            elseif obj.Iteration >= obj.MaxSteps
                is_done = true;
                target_x0 = x_curr; 
                next_x = target_x0;
            end
            
            reason='running';
            converged=is_done && abs(y_feature)<=obj.Threshold && is_physically_close && ...
                obj.Iteration>3 && ~isnan(max_valid_length) && max_valid_length>obj.TargetLength;
            if converged, reason='converged';
            elseif is_done, reason='max_steps'; end
            obj.LastStep=struct(iteration=obj.Iteration,converged=converged, ...
                reason=reason,feature=y_feature,physicallyClose=is_physically_close, ...
                maxLength=max_valid_length,gain=obj.EstimatedGain,used=x_curr,next=next_x);

            % Save state for the next step
            obj.PrevX = x_curr;
            obj.PrevYFeature = y_feature;
            obj.CurrentX = next_x;
            
            % =========================================================
            % PART 4: Forward Prediction
            % =========================================================
            predicted_y_seq = obj.generatePrediction(y_feature, next_x, ...
                x_curr, length(y_sequence));
        end
        
        function refresh_step_limit(obj)
            obj.Iteration = 0;
        end
    end
    
    methods (Access = private)
        
        % -------------------------------------------------------------
        % HELPER: Extract Characteristic Value from Block
        % -------------------------------------------------------------
        function [y_feature, max_valid_length] = extractFeature(obj, y_sequence)
            raw_M = length(y_sequence);
            % If it's a single point, just return it
            if raw_M == 1
                y_feature = y_sequence(1);
                max_valid_length = NaN;
                return;
            end
            
            % Step A: Group Averaging (Downsampling)
            M = obj.BlockSize;
            if raw_M > M && M > 0
                group_size = floor(raw_M / M);
                y_ds = zeros(1, M);
                for i = 1:M
                    start_idx = (i-1)*group_size + 1;
                    if i == M
                        end_idx = raw_M; % Catch remainder
                    else
                        end_idx = i*group_size;
                    end
                    y_ds(i) = mean(y_sequence(start_idx:end_idx), 'omitnan');
                end
            else
                y_ds = y_sequence;
                M = length(y_ds);
            end
            
            % Step B: Robust Fit to extract the end-trend
            if M > 2
                t = (1:M)';
                % Suppress iteration limit warnings from robustfit for clean console
                warnStruct = warning('off', 'stats:statrobustfit:IterationLimit');
                warnStruct2 = warning('off', 'stats:statrobustfit:IllConditioned');
                
                % robustfit(X, Y) returns [intercept; slope]
                b = robustfit(t, y_ds(:));
                
                warning(warnStruct);
                warning(warnStruct2);
                
                % The feature is the fitted trajectory evaluated at the end of the block
                y_feature = b(1) + b(2) * M;
                T1 = (obj.Threshold - b(1)) / b(2) / M * raw_M;
                T2 = (-obj.Threshold - b(1)) / b(2) / M * raw_M;             
            else
                y_feature = y_ds(end);
                T1 = ((obj.Threshold - y_ds(1)) / (y_ds(2) - y_ds(1)) + 1) / M * raw_M;
                T2 = ((-obj.Threshold - y_ds(1)) / (y_ds(2) - y_ds(1)) + 1) / M * raw_M;
            end
            if T1 * T2 < 0
                max_valid_length = max(T1, T2);
            elseif T1 > 0 && min(T1,T2) < raw_M
                max_valid_length = max(T1, T2) - min(T1,T2);
            else
                max_valid_length = NaN;
            end
        end
        
       % -------------------------------------------------------------
        % HELPER: Dynamic Gain Estimation
        % -------------------------------------------------------------
        function updateLocalGain(obj, curr_x, curr_y)
            if ~isnan(obj.PrevX) && abs(curr_x - obj.PrevX) > 1e-6
                g_raw = (curr_y - obj.PrevYFeature) / (curr_x - obj.PrevX);
                if obj.PlantDirection == 0
                    g_sign = g_raw;
                elseif obj.PlantDirection == 1
                    g_sign = max(g_raw, 0);
                else
                    g_sign = min(g_raw, 0);
                end
                % Exponential moving average to smooth noisy gradients
                obj.EstimatedGain = 0.5 * obj.EstimatedGain + 0.5 * g_sign;
            end
            
            % Prevent divide-by-zero or excessively small gains
            if abs(obj.EstimatedGain) < abs(obj.MinGain)
                obj.EstimatedGain = obj.MinGain;
            end
        end
        
        % -------------------------------------------------------------
        % CONTROL ALGORITHM 1: Velocity-Form PI Controller
        % -------------------------------------------------------------
        function delta_x = computePI(obj, y_feature)
            % Target is 0, so error = 0 - y_feature
            error = -y_feature;
            
            if isnan(obj.LastError)
                obj.LastError = error;
            end
            
            delta_error = error - obj.LastError;
            
            % The sign is robustly handled by obj.EstimatedGain
            eff_Kp = obj.Kp / (abs(obj.EstimatedGain) + 1e-2) * obj.PlantDirection;
            eff_Ki = obj.Ki / (abs(obj.EstimatedGain) + 1e-2) * obj.PlantDirection;
            
            % Velocity PI equation
            delta_x = eff_Kp * delta_error + eff_Ki * error;
            
            obj.LastError = error;
        end
        
        % -------------------------------------------------------------
        % CONTROL ALGORITHM 2: Lightweight Receding Horizon MPC
        % -------------------------------------------------------------
        function delta_x = computeMPC(obj, y_feature)
            % 1-Step ahead prediction: y_next = y_curr + g * delta_x
            % Cost function J = (0 - y_next)^2 + Lambda * (delta_x)^2
            % Analytical solution minimizing J yields:
            
            g = obj.EstimatedGain;
            lambda = obj.MPCPenalty;
            
            % Solve for optimal delta_x
            delta_x = (-g * y_feature) / (g^2 + lambda);
        end
        
        % -------------------------------------------------------------
        % HELPER: Strict Physical Convergence Check
        % -------------------------------------------------------------
        function is_close = checkPhysicalConvergence(obj, y_sequence)
            raw_M = length(y_sequence);
            if raw_M < 2
                is_close = abs(y_sequence(1)) <= obj.Threshold;
                return;
            end
            y_sequence = smooth(y_sequence, 'sgolay', 3);
            % Assess the second half (tail) of the block
            y_tail = y_sequence(ceil(raw_M/2):end);
            tail_ratio_within_threshold = sum(abs(y_tail) <= obj.Threshold) / length(y_tail);
            is_close = (tail_ratio_within_threshold >= 0.8);
        end
        
        % -------------------------------------------------------------
        % HELPER: Generate Predictive Trajectory
        % -------------------------------------------------------------
        function predicted_y_seq = generatePrediction(obj, y_feature, next_x, curr_x, raw_M)
            predicted_y_seq = zeros(1, raw_M);
            
            % Predict the next feature based on local gradient (dy/dx)
            g = obj.EstimatedGain;
            expected_next_feature = y_feature + g * (next_x - curr_x);
            
            % Apply physical saturation limit to the target prediction
            expected_next_feature = max(min(expected_next_feature, obj.YLimit), -obj.YLimit);
            
            if raw_M == 1
                % Single step update: directly return the predicted next state
                predicted_y_seq(1) = expected_next_feature;
            else
                % Block update: Linear interpolation from current feature to next expected feature
                for k = 1:raw_M
                    % Calculate linear step
                    val = y_feature + (expected_next_feature - y_feature) * (k / raw_M);
                    
                    % Enforce limits at every step
                    predicted_y_seq(k) = max(min(val, obj.YLimit), -obj.YLimit);
                end
            end
        end
    end
end