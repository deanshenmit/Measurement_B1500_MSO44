classdef B1500_Controller < handle
    % B1500_Controller: GPIB driver for the Keysight B1500A semiconductor parameter analyzer.
    %{
    PHYSICAL INSTRUMENT
      Keysight B1500A semiconductor device analyzer at GPIB0::17::INSTR.
      The mainframe houses several plug-in modules; this driver assumes:
        - SPGU module on slots that map to channels 1, 2  (pulse generator,
          supports both PG and ALWG firmware modes).
        - HRSMU/MPSMU modules on slots that map to channels 3..10
          (high-resolution / medium-power source-measure units, voltage
          source + current ammeter or vice-versa).
      Channel 0 is GNDU (ground unit, common return).

    LIFECYCLE
      ctor                 visadev() open, *RST, FMT 1,1 (ASCII output),
                           Connected=true, Timeout=30s, terminator LF.
      initialize_SMU(chs, p)
                           Per-channel: AAD (ADC type), CMM (compliance-side
                           measurement), CN (output relay on), RI (current
                           range). Then global: FL 1, AIT (integration time),
                           AZ 0 (auto-zero off).
                           p.ADCType: 0=high-speed, 1=high-resolution.
                           p.IRange: 0=auto, 11..=fixed ranges.
                           p.ADCIntMode: 0=Auto, 1=Manual, 2=PLC.
                           p.ADCFactor: integration coefficient (see
                                         B1500 manual Table 4-10).
      initialize_SPGU(p)   SIM (PG vs ALWG), ODSW 1,0,0 (pulse switch
                           disabled), SER (load impedance, 0.1..1M Ω).
                           p.mode = "PG" or "ALWG".
                           p.loadZ = load resistance.
      smooth_force(N, src) Linear ramp 0->target over N steps for one or
                           more DV/DI commands (compliance grows along with
                           the force value to stay safe).
      smooth_zero(N, chs)  Reverse: ramps every active channel to zero in
                           lockstep, regardless of source type. Used by the
                           destructor and emergency catches in ExpScript.
      executeMeasurement(cmd, qry [,timeoutSeconds])
                           Issue a measurement trigger ("XE", "SRP") and
                           *OPC? is ONE blocking query; SPST? polls with an
                           optional deadline (legacy default remains unbounded). Temporarily overrides/restores VISA timeout.
                           Returns diagnostics and saves LastMeasurementWait;
                           invalid response/read timeout preserves its cause in
                           B1500:MeasurementWaitFailed. No retry/query after a
                           failed blocking read (a late response may be pending).
                           ctor optionally accepts a transport for offline tests.
      shutdown(switchOff)  Polite stop. switchOff=true: DZ (force 0V) then
                           CL (open relay); false: SPP (stop pulse) and CL 1
                           only.
      disconnect           Close visadev. Idempotent.
      delete (destructor)  Queries *LRN? 0 to find live channels; rams SPGU
                           to halt with SPP if any of {1,2} are on; smooth-
                           ramps SMU channels {3..10} to zero; CL on every
                           channel. Always called on object destruction.

    DATA OUT: fetchData()
      Reads one comma-delimited line from the read buffer (timeout-aware)
      and returns a struct array. Each element corresponds to one column
      of the response; columns are detected by re-occurrence of the same
      channel ID in the header sequence. Per-element fields:
        .channel    1..10 from header letter A..J (V => 0 = GNDU)
        .isForce    header status W or E (sweep source / forced value)
        .isError    header status not in {N, W, E}
        .isTime     data-type T (time) or X (sample index)
        .isMeasure  not Force AND not Time
        .isVoltage  data-type V
        .isCurrent  data-type I
        .unit       'V' | 'A' | 'Hz' | 'F' | 'Ω' | 'S' | 'H' | 's' | ''
        .data       column vector of doubles (after stripping 3-char header)

    Static helper: mapChannelsToTerms(channels, refChannels, refTerms)
      Maps numeric channel ids to user-supplied terminal names ('Drain',
      'Gate', etc.) for nicer plot legends. Unmatched channels become
      "Error".

    SAFETY NOTES
      - Never delete the object handle while voltages are still applied
        outside this driver's tracking — it can only ramp down what *LRN?
        reports as enabled.
      - smooth_zero polls Timeout=30s per query: long ramps need patience.
      - executeMeasurement ALWAYS checks ERRX? before issuing the command;
        if a queued error exists it accumulates the next 100 errors and
        throws B1500:IntrinsicError.
    %}

    properties
        ResourceID
        VisaObj
        IRange
        ADCType
        Connected = false;
        SwitchOn = false;
        LastMeasurementWait = struct([]);
    end
    
    methods
        function obj = B1500_Controller(transport)
            %% Initializing
            obj.ResourceID = 'GPIB0::17::INSTR';
            if nargin<1, obj.VisaObj=visadev(obj.ResourceID);
            else, obj.VisaObj=transport; end
            obj.Connected = true;
            obj.VisaObj.Timeout = 30;
            obj.IRange = 0;
            obj.ADCType = 1; % High resolution
            configureTerminator(obj.VisaObj, 'LF');
            %% Resetting
            writeline(obj.VisaObj, '*RST'); 
            %% Specifiy format
            writeline(obj.VisaObj, 'FMT 1,1'); 
            % FMT format [,mode]
            % format: 1-ASCII(12 digits with header)
            % mode: 1-Data of the primaty sweep source
        end
        
        function initialize_SMU(obj, channels, params)
            if isfield(params, 'ADCType') && ~isempty(params.ADCType)
                obj.ADCType = params.ADCType;
            end
            if isfield(params, 'IRange') && ~isempty(params.IRange)
                obj.IRange = params.IRange;
            end
            for channel = channels                
                %% Sets ADC type
                obj.write(sprintf('AAD %g,%g', channel, obj.ADCType));
                % AAD chnum[,type]
                % type: 0- High speed, 1- High resolution
                
                %% Sets compliance side measurement (i.e. Apply V, Measure I)
                obj.write(sprintf('CMM %g,0', channel));
                % CMM chnum, mode 
                % mode: 0-compliance side measurement

                %% Enable channels
                obj.write(sprintf('CN %g', channel));
                %% Set current measurement range
                obj.write(sprintf('RI %g,%g', channel, obj.IRange));
                % RI chnum, range
                % range: 0- Auto, 11- 1nA, 12- 10nA, 13- 100nA...
            
            end
            
            if ~isempty(channel)
                obj.SwitchOn = true;
            end

            %% Opens the SMU filter 
            obj.write('FL 1'); 
            % FL mode[,chnum]

            %% Sets integration time / averaging
            obj.write(sprintf('AIT %g,%g,%g', obj.ADCType, params.ADCIntMode, params.ADCFactor));
            % AIT type,mode[,N]
            % type: 0- High speed, 1- High resolution
            % mode: 0- Auto, 1- Manual, 2- PLC
            % N: See Table 4-10 t1-m1 setting gives int. time = N x 80us

            %% Sets ADC auto-zeroing
            obj.write('AZ 0');
            % AZ mode
            % mode: 0- OFF, 1- ON
        end

        function initialize_SPGU(obj, params)

            %% Set PG mode for SPGU
            if params.mode == "PG"
                obj.write('SIM 0');
            elseif params.mode == "ALWG"
                obj.write('SIM 1');
            else
                error('B1500:UnknownMode', 'Mode "%s" is not defined.', params.mode);
            end
            % SIM mode
            % mode: 0- PG, 1- ALWG

            %% Disable the pulse switch
            obj.write(sprintf('ODSW 1,0,0'));
            % ODSW chnum, state [,normal, [delay, width]]
            % state: 0- disabled, 1- enabled
            % normal: 0- normally open, 1- normally closed
            % delay: (PG only), delay from start of pulse output to changeover of pulse
            % width: (PG only), duration to hold the switched state
            
            %% Set load impedance (!)
            obj.write(sprintf('SER 1,%g', params.loadZ));
            % SER chnum, loadZ(0.1 to 1M) 

            %% Do not enable channels because it will output 0V
            % obj.write(sprintf('CN 1'));            
        end

        function t = get_time(obj)
            obj.write('TSQ');
            rawStr = readline(obj.VisaObj);
            t_str = char(rawStr);
            t = str2double(t_str(4:end));
        end

        function smooth_force(obj, ramping_number, source_params)
            %% Force Vread to D, and offset current
            if isempty(fieldnames(source_params))
                return;
            end
            for ratio = linspace(0,1,ramping_number)
                for idx = 1:numel(source_params)
                    obj.write(sprintf('D%s %g,%g,%g,%g', source_params(idx).type,...
                        source_params(idx).channel, source_params(idx).range,...
                        source_params(idx).value * ratio, ...
                        source_params(idx).comp * (ratio + 0.05) / 1.05));
                end
                pause(0.001);
            end
            % DV chnum, vrange, voltage[,Icomp[,comp_polarity[,irange]]]
            % vrange: 0-auto ranging
            % comp_polarity: 0-auto (same polarity as voltage), 1-uses Icomp specified

        end

        function smooth_zero(obj, ramping_number, channels)
            %% Slowly force GND to multiple channels synchronously
            % channels: array of channel numbers, e.g., [3, 4, 5]
        
            num_ch = numel(channels);
            ch_metadata = struct(); % To store the state of each channel
        
            % Step 1: Pre-query all channels to gather their current state
            for i = 1:num_ch
                ch = channels(i);
                lrn_response = obj.query(sprintf('*LRN? %d', ch));
                
                % Parse response: "DV ch,range,val,comp..." or "DI ch,range,val,comp..."
                tokens = strsplit(lrn_response, ',');
                
                ch_metadata(i).cmd_type = tokens{1}(1:2); 
                ch_metadata(i).range    = str2double(tokens{2});
                ch_metadata(i).init_val = str2double(tokens{3});
                ch_metadata(i).init_comp = str2double(tokens{4});
                ch_metadata(i).id       = ch;
            end
        
            %% Step 2: Synchronous Ramp Down Loop
            % We iterate through the ratio once, but update all channels inside
            for ratio = linspace(1, 0, ramping_number)
                for i = 1:num_ch
                    target_val  = ch_metadata(i).init_val * ratio;
                    target_comp = ch_metadata(i).init_comp * ratio;
                    
                    % Write to hardware immediately
                    obj.write(sprintf('%s %d,%g,%g,%g', ...
                        ch_metadata(i).cmd_type, ...
                        ch_metadata(i).id, ...
                        ch_metadata(i).range, ...
                        target_val, ...
                        target_comp));
                end
                % Pause once per step after all channels are updated
                pause(0.001); 
            end
        
            %% Step 3: Final safety check for all channels
            % for i = 1:num_ch
            %     obj.write(sprintf('%s %d,%g,0,0', ...
            %         ch_metadata(i).cmd_type, ...
            %         ch_metadata(i).id, ...
            %         ch_metadata(i).range));
            % end
        end

        function info=executeMeasurement(obj,cmd,qry,timeoutSeconds)
            cmd=string(cmd); qry=string(qry);
            if nargin<4
                timeoutSeconds=obj.VisaObj.Timeout;
                if qry=="SPST", timeoutSeconds=Inf; end % Preserve legacy unbounded SPGU runs.
            end
            validateattributes(timeoutSeconds,{'numeric'},{'scalar','real','positive'});
            assert(ismember(cmd,["XE","SRP"])&&ismember(qry,["OPC","SPST"]), ...
                'B1500:MeasurementArgument','Use XE/SRP with OPC/SPST.');
            obj.LastMeasurementWait=struct([]);
            commandErrors=obj.query('ERRX?'); obj.checkCommandErrors(commandErrors);
            previousTimeout=obj.VisaObj.Timeout;
            restore=onCleanup(@()obj.restoreTimeout(previousTimeout));
            if isfinite(timeoutSeconds), obj.VisaObj.Timeout=timeoutSeconds; end
            info=struct(command=char(cmd),waitMode=char(qry),timeoutSeconds=timeoutSeconds, ...
                elapsedSeconds=0,lastResponse='',complete=false,errorIdentifier='',errorMessage='');
            started=tic;
            try
                obj.write(char(cmd));
                if qry=="OPC"
                    % Manual4-161/162: one blocking query returns ASCII1 only on completion.
                    response=obj.query('*OPC?'); info.lastResponse=response;
                    assert(strcmp(response,'1'),'B1500:CompletionResponse', ...
                        'Unexpected *OPC? response: %s',response);
                else
                    while true
                        remaining=timeoutSeconds-toc(started);
                        assert(remaining>0,'B1500:CompletionTimeout','SPGU completion deadline exceeded.');
                        obj.VisaObj.Timeout=min(previousTimeout,remaining);
                        response=obj.query('SPST?'); info.lastResponse=response;
                        assert(~isempty(response)&&ismember(response(1),'01'), ...
                            'B1500:CompletionResponse','Unexpected SPST? response: %s',response);
                        if response(1)=='0', break; end
                        pause(min(.5,max(0,timeoutSeconds-toc(started))));
                    end
                end
                info.complete=true; info.elapsedSeconds=toc(started);
                obj.LastMeasurementWait=info;
            catch cause
                info.elapsedSeconds=toc(started); info.errorIdentifier=cause.identifier;
                info.errorMessage=cause.message; obj.LastMeasurementWait=info;
                failure=MException('B1500:MeasurementWaitFailed', ...
                    '%s/%s completion failed after %.3g s (budget %.3g s, last response "%s"). %s', ...
                    cmd,qry,info.elapsedSeconds,timeoutSeconds,info.lastResponse,cause.message);
                failure=addCause(failure,cause); throw(failure);
            end
        end

        function checkCommandErrors(obj, commandErrors)
            if  startsWith(commandErrors, '+0')
                return
            end
            for i = 1:100
                buffer = obj.query('ERRX?');
                if ~startsWith(buffer, '+0')
                    commandErrors = [commandErrors, '\n', buffer];
                else
                    break
                end
            end
            error('B1500:IntrinsicError', commandErrors);
        end

        function shutdown(obj, switchOff)
            if nargin < 2, switchOff = false; end
            if switchOff && obj.SwitchOn
                obj.write('DZ');
                obj.write('CL');
                obj.SwitchOn = false;
            else
                obj.write('SPP');
                obj.write('CL 1');
            end
        end
        
        function disconnect(obj)
            % DESTRUCTOR: Cleanly close connection
            if obj.Connected && ~isempty(obj.VisaObj)
                delete(obj.VisaObj);
            end
            obj.Connected = false;
        end
        
        function delete(obj)
            % DESTRUCTOR: Safely ramp down and turn off all active channels
            % Query which output switches are currently ON
            % Response format: "CN chnum,chnum..." or "CL"
            if ~obj.Connected || isempty(obj.VisaObj)
                return;
            end
            active_list = obj.query('*LRN? 0');
            
            if startsWith(active_list, 'CN')
                % Remove 'CN' and split by comma to get individual channel numbers
                channels_str = strsplit(active_list(3:end), ',');
                active_channels = str2double(channels_str);
                
                % Process SPGU channels first (Logic stop)
                spgu_active = false;
                for ch = active_channels
                    if ch == 1 || ch == 2
                        spgu_active = true;
                    end
                end
                % Stop pulse output for SPGU channels
                if spgu_active
                    obj.write('SPP');
                end

                % Process SMU channels (Smooth ramp down)
                smu_active = active_channels(active_channels >= 3 & active_channels <= 10);
                if ~isempty(smu_active)
                    % Using a default ramping step of 100 for safety
                    obj.smooth_zero(100, smu_active);
                    obj.write('DZ');
                end 

                % Final Physical Disconnect (Relay open)
                % Send CL command for all channels found in active_list
                % Syntax: CL chnum, chnum...
                obj.write(['CL ' active_list(3:end)]);
                
            end
            % Channels are already off
            fprintf('B1500: All channels are safely OFF.\n');

            obj.disconnect();
        end

        function restoreTimeout(obj,value)
            obj.VisaObj.Timeout=value;
        end

        % Helper wrapper for writing commands
        function write(obj, cmd)
            writeline(obj.VisaObj, cmd);
        end

        function writeBinary(obj, data)
            write(obj.VisaObj, data, "uint8");
        end
        
        % Helper wrapper for queries
        function resp = query(obj, cmd)
            resp = writeread(obj.VisaObj, cmd);
            resp = strtrim(resp);
            resp = char(resp);
        end

        % Fetch and Parse Raw Data
        function output = fetchData(obj)
            % Fetches raw string data from B1500 and converts it to a numeric matrix.
            % Each column represents a different channel/type in the order received.
            
            % 1. Read the entire line until the terminator (\n)
            % Ensure obj.VisaObj.Timeout is high enough for your sweep duration!
            try
                rawStr = readline(obj.VisaObj);
                if isempty(rawStr)
                    error('noData');
                end
            catch
                error('B1500:ReadError', 'Failed to read data.');
            end
            
            
            % 2. Split the string by commas into a string array
            % split() is more robust than textscan for simple comma delimiters
            tokens = split(rawStr, ',');
            
            % 3. Extract the numeric part and convert to double
            % B1500 data usually looks like "NAI-001.234E-09"
            % We strip the first 3 chars (Header) and convert the rest
            rawData = cellfun(@(x) str2double(x(4:end)), tokens);
            
            % 4. Store the headers to identify channels automatically
            headers = cellfun(@(x) x(1:3), tokens, 'UniformOutput', false);
            channelIDs = cellfun(@(x) x(2:3), headers, 'UniformOutput', false);
            
            % 5. Find where the first channel repeats to determine the "stride"
            firstID = channelIDs{1};
            occurrences = find(strcmp(channelIDs, firstID));
            
            if numel(occurrences) > 1
                numChannels = occurrences(2) - occurrences(1);
            else
                numChannels = numel(channelIDs);
            end
            
            % 6. Reshape: Each column is a channel, each row is a measurement point
            dataMatrix = reshape(rawData, numChannels, [])';
            
            % 7. Extract unique channel names to label the output
            uniqueHeaders = headers(1:numChannels);
            
            % 6. Initialize Output Struct Array
            output = struct('isForce', {}, 'isError', {}, 'isTime', {}, ...
                'isMeasure', {}, 'channel', {}, 'isVoltage', {}, 'isCurrent', ...
                {}, 'unit', {}, 'data', {});
        
            % Mapping for Units based on Data Type (Char C) 
            unitMap = struct('V','V', 'I','A', 'F','Hz', 'C','F', 'Z','Omega', ...
                             'Y','S', 'L','H', 'T','s', 'X','');
        
            for i = 1:numChannels
                h = uniqueHeaders{i};
                statChar = h(1); % A: Status
                chanChar = h(2); % B: Channel number 
                typeChar = h(3); % C: Data type 
        
                % Determine metadata based on documentation
                % 'W' and 'E' represent sweep source/force data 
                output(i).isForce = (statChar == 'W' || statChar == 'E');

                % 'N' represent normal without errors 
                output(i).isError = ~(statChar == 'N' || output(i).isForce);
                
                % 'T' is Time type; 'X' is sampling index 
                output(i).isTime = (typeChar == 'T' || typeChar == 'X');
                
                % Measurement status codes like 'N', 'T', 'C', 'V' [cite: 213, 214]
                % If it's not Force and not Time, it's generally Measurement Data
                output(i).isMeasure = ~output(i).isForce && ~output(i).isTime;
                
                % Save channel ID (e.g., 'A' for SMU1, 'V' for GNDU) 
                if chanChar >= 'A' && chanChar <= 'J'
                    output(i).channel = double(chanChar) - 64; % 'A'->1, 'B'->2... 'J'->10
                elseif chanChar == 'V'
                    output(i).channel = 0; % GNDU is commonly mapped to 0 
                else
                    output(i).channel = NaN; % Unknown or 'Z' (extraneous) 
                end
                
                output(i).isVoltage = (typeChar == 'V');
                output(i).isCurrent = (typeChar == 'I');
        
                % Assign unit from map 
                if isfield(unitMap, typeChar)
                    output(i).unit = unitMap.(typeChar);
                else
                    output(i).unit = '';
                end
        
                % Assign data column
                output(i).data = dataMatrix(:, i);
            end
        end
    end

    methods (Static)
        function terminals = mapChannelsToTerms(channels, refChannels, refTerms)
        % MAPCHANNELSTOTERMS Maps measured channel IDs to their human-readable terminal names.
        %
        % Inputs:
        %   currentChannels - Array of numeric channel IDs found in the raw data (List A)
        %   refChannels     - Array of numeric IDs from your configuration (List B)
        %   refTerms        - Cell array of strings representing terminal names (List C)
        %
        % Output:
        %   terminals       - Cell array of names corresponding to currentChannels. 
        %                     Returns 'Error' if a channel is not found in the reference list.
        
            % 1. Pre-allocate the output cell array with 'Error' as the default value
            % Using repmat ensures the size matches the input measurement list
            terminals = repmat("Error", size(channels));
        
            % 2. Use ismember to find the mapping between List A and List B
            % Lia: Logical array, true where currentChannels exists in refChannels
            % Locb: Index array, showing the position of each currentChannel in refChannels
            [Lia, Locb] = ismember(channels, refChannels);
        
            % 3. Replace the 'Error' values with the actual names from refTerms (List C)
            % Only perform mapping for indices where a match was found (Lia == true)
            % We use Locb(Lia) to extract the correct sequence of indices from List C
            if any(Lia)
                terminals(Lia) = refTerms(Locb(Lia));
            end
    
        end
    end
end