function flights = pasin_flight_inventory(base_dir)
% flights = pasin_flight_inventory(base_dir)
%
% opr_ndh addition. Lists the BAS PASIN-2 flights under base_dir from their
% board folders (<flight>_<Port|Star|Belly>, any letter case, e.g. T11A_port,
% T05A_belly) and, for each flight, what was recorded. Only file names are
% read (no data), e.g. T09APort_20191226221529_TxP1234_RxP1_C13L1_T01_0000.mat.
%
% flights: struct array, one per flight, sorted by start time:
%   .name           e.g. 'T09A'
%   .start          datenum (UTC) of the earliest file time stamp
%   .stop           datenum (UTC) of the latest file time stamp (+20 s file)
%   .date_str       'YYYYMMDD' of .start (the day its segments are named for)
%   .folders        struct: .Port/.Star/.Belly = full folder path ('' if none)
%   .num_files      struct: .Port/.Star/.Belly = number of data files
%   .wf_adc         N x 2 [wf adc] combinations with at least one file
%   .adcs           receivers recorded with all five waveforms, as
%                   default_radar_params_2019_Antarctica_TObas_rds maps them
%   .unknown        file name combinations that match no waveform (cellstr)
%
% Waveforms (as in the 2019 defaults): wf 1 TxP1234 C13L1, wf 2 TxP1234 C13L4,
% wf 3 TxP1234 J13L4, wf 4 TxS9ABC C13L4, wf 5 TxS9ABC J13L4. Receivers: RxP1-4
% adc 1-4, RxB5-8 adc 5-8, RxS9/A/B/C adc 9-12.
%
% Nick Holschuh / Claude, 2026-12-17

wf_keys = {'TxP1234_C13L1','TxP1234_C13L4','TxP1234_J13L4','TxS9ABC_C13L4','TxS9ABC_J13L4'};
adc_names = {'RxP1','RxP2','RxP3','RxP4','RxB5','RxB6','RxB7','RxB8','RxS9','RxSA','RxSB','RxSC'};
board_names = {'Port','Star','Belly'};

entries = dir(base_dir);
entries = entries([entries.isdir]);
tokens = regexp({entries.name},'^(T\d+[A-Za-z]?)_(port|star|belly)$','tokens','once','ignorecase');
is_board = ~cellfun(@isempty,tokens);
entries = entries(is_board);
tokens = tokens(is_board);
flight_names = unique(cellfun(@(t) upper(t{1}),tokens,'UniformOutput',false));

flights = struct('name',{},'start',{},'stop',{},'date_str',{},'folders',{}, ...
  'num_files',{},'wf_adc',{},'adcs',{},'unknown',{});
for flight_idx = 1:length(flight_names)
  flight = [];
  flight.name = flight_names{flight_idx};
  flight.start = inf;
  flight.stop = -inf;
  flight.folders = struct('Port','','Star','','Belly','');
  flight.num_files = struct('Port',0,'Star',0,'Belly',0);
  flight.wf_adc = zeros(0,2);
  flight.unknown = {};
  for entry_idx = find(cellfun(@(t) strcmpi(t{1},flight.name),tokens))
    board = board_names{strcmpi(tokens{entry_idx}{2},board_names)};
    folder = fullfile(base_dir,entries(entry_idx).name);
    fns = dir(fullfile(folder,'*.mat'));
    fns = {fns.name};
    fns = fns(cellfun(@isempty,regexp(fns,'_pri\.mat$')));
    flight.folders.(board) = folder;
    flight.num_files.(board) = length(fns);
    if isempty(fns)
      continue;
    end
    % Time stamps (UTC, to the second) of every file
    stamps = regexp(fns,'_(\d{14})_','tokens','once');
    stamps = stamps(~cellfun(@isempty,stamps));
    stamps = datenum(cellfun(@(s) s{1},stamps,'UniformOutput',false),'yyyymmddHHMMSS');
    flight.start = min(flight.start,min(stamps));
    flight.stop = max(flight.stop,max(stamps)+20/86400);
    % Tx-Rx-waveform combinations
    combos = regexp(fns,'_(Tx[A-Za-z0-9]+)_(Rx[A-Za-z0-9]+)_([CJ]\d+L\d)_','tokens','once');
    combos = combos(~cellfun(@isempty,combos));
    combo_strs = unique(cellfun(@(c) sprintf('%s_%s_%s',c{1},c{2},c{3}),combos,'UniformOutput',false));
    for combo_idx = 1:length(combo_strs)
      parts = strsplit(combo_strs{combo_idx},'_');
      wf = find(strcmp([parts{1} '_' parts{3}],wf_keys));
      adc = find(strcmp(parts{2},adc_names));
      if isempty(wf) || isempty(adc)
        flight.unknown{end+1} = combo_strs{combo_idx};
      else
        flight.wf_adc(end+1,:) = [wf adc];
      end
    end
  end
  flight.wf_adc = unique(flight.wf_adc,'rows');
  flight.adcs = [];
  for adc = 1:12
    if all(ismember(1:5,flight.wf_adc(flight.wf_adc(:,2)==adc,1)))
      flight.adcs(end+1) = adc;
    end
  end
  flight.date_str = datestr(flight.start,'yyyymmdd');
  flights(end+1) = flight;
end
[~,sort_idxs] = sort([flights.start]);
flights = flights(sort_idxs);
