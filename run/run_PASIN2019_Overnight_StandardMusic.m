% run_PASIN2019_Overnight_StandardMusic.m
%
% Whole-season processing of the BAS PASIN-2 2019/20 data (every flight folder
% under base_dir) into a standard (beamformed, multilooked) product and a MUSIC
% 3D (tomographic) product, with one frame per straight flight line. One
% MATLAB session runs every stage in order and blocks until the cluster jobs
% finish; it does whatever is missing and reuses what exists:
%
%   A  pasin_flight_inventory: flights, start times, receivers recorded
%   B  preprocess for days not yet in the parameter sheet, one dataset per UTC
%      day (preprocess names segments <YYYYMMDD>_NN and splits them at time
%      gaps, so each flight becomes its own segment or segments). A one-flight
%      day reads its raw folders directly, with the folder names as board
%      names (their letter case varies). A day with several flights has its
%      files linked into <links_dir>/<YYYYMMDD>_<Port|Star|Belly> first:
%      separate datasets for one day would reuse segment names and overwrite
%      each other's rows. The day maps the receivers recorded on all its
%      flights (belly where it worked). New rows go into the sheet with
%      param_txt_to_xls. Headers already written are reused.
%   C  pasin_make_gps: an OPR gps file per BAS navigation file
%      (gps_bas_<name>.mat; one BAS file can cover two flights)
%   D  each segment gets the gps file covering its raw-file time span
%      (IMU solution first, then GNSS-only), set as records.gps.fn
%   E  records_create for segments without a records file (in this session)
%   F  (delete_old_files) deletes everything made with earlier frames, which
%      new frame numbering would leave stale or which the cluster could take as
%      already done: CSARP_qlook, CSARP_layer (the surface; qlook remakes it),
%      the Step 4 CSARP_sar_phase_ndh and CSARP_standard_phase_ndh, this
%      script's own output and temporary (CSARP_*_tmp) folders, frames backups
%   G  frames_straight_lines: one frame per straight line plus its turns
%   H  qlook of all frames -> CSARP_<qlook_path>, and the surface into
%      layerData. Must finish before I is set up: sar() reads the surface
%      from layerData when it builds its coordinate file.
%   I  per segment, one chain run in series:
%      fk SAR -> CSARP_<sar_path>
%      array 'standard' -> CSARP_<standard_path>
%      array 'music', tomo_en -> CSARP_<music_path>
%
% The parameter sheet (opr_params_ndh) gains the new days' rows on the
% machine this runs on: commit it there afterwards. records.gps.fn is set in
% memory only (Stage D prints the choice for every segment).
%
% Products (gRadar.out_path/rds/2019_Antarctica_TObas/):
%   CSARP_<standard_path>/<seg>/Data_<seg>_FFF.mat: every available receiver
%     (rx_adcs), the 1 us (wf 1) and 4 us (wf 2) port-transmit images combined
%     as in qlook (qlook.img_comb), 11-line (line_rng -5:5) multilook, every
%     6th line kept (dline 6).
%   CSARP_<music_path>/<seg>/Data_img_01_<seg>_FFF.mat: wf 2 (port transmit,
%     4 us) on every available receiver; MUSIC, Nsv 64 look directions, Nsrc 2,
%     3 x 11 bin x line snapshots, Tomo field holds the full 3D image.
%
% Receivers: both wings (port adc 1-4, starboard adc 9-12) and the belly
% (adc 5-8) wherever the segment's sheet row maps it (records.data_map). New
% days map the belly when every flight of the day recorded it with all five
% waveforms (T04/T05 have belly folders); the T09A/T10A rows already in the
% sheet map no belly (it failed from T09 on) and use the 8 wing channels.
%
% Known limits:
%   - chan_equal_dB/deg are zero in the 2019 defaults (no channel
%     equalization has been estimated). Both products sum or invert across
%     channels, so channel gain/phase errors and the 2019 per-ADC one-sample
%     slips (90 deg at 150 MHz) blur the standard image and bias MUSIC
%     directions of arrival.
%   - Both wings: a port and a starboard array of four elements ~1.6 m apart,
%     ~7 m apart across the fuselage. The combined array is coherent only if
%     the Port and Star recorders share a clock; if they do not, the
%     standard image loses across-track focusing and MUSIC sees two
%     incoherent subarrays. Set rx_adcs_use = 1:4 to fall back to one wing.
%   - Boards are matched by file index within a segment (preprocess uses
%     board 1's file numbering for all boards). records_create_sync (opr_ndh)
%     realigns boards by file time and marks missing records bad, and prints
%     the fraction for each board; a board with many missing files loses those
%     records rather than shifting them.
%   - Run time: preprocess writes a header per raw file (about an hour for
%     T09A+T10A in 'debug' mode) and records_create loads every board's
%     headers, both in this session, before the cluster stages start.
%   - Tomo output is Nt x (Nsv+1) x Nx single per frame: a 40 km frame at 15 m
%     line spacing is ~2700 lines, so several GB per frame. frame_opts
%     .max_frame_m = 50 km (the toolbox's rds default frame length) splits
%     longer lines into equal parts to keep array jobs within memory; set it
%     to inf to keep every line whole.
%
% Nick Holschuh / Claude, 2026-12-17

%% User Setup
% =====================================================================
param_fn_name = 'rds_param_2019_Antarctica_TObas.xlsx';
day_seg_regexp = '.*';              % whole season; e.g. '^2019122[67]_' for T09A/T10A only
cluster_type = 'slurm';             % qlook/sar/array; 'debug' to step through interactively

base_dir = '/kucresis/scratch/data/PASIN/2019_Antarctica_TObas';     % raw flight folders
nav_dir = fullfile(base_dir,'GPS_IMU','Terapos_Grav_final');        % BAS navigation *.txt
% Per-day board folders of symbolic links, made only for UTC days with more
% than one flight (Stage B): must be writable, readable from the cluster
% nodes, and stay in place (those days' sheet rows point at it). Default:
% beside the products in dataproducts (gRadar.out_path).
global gRadar;
links_dir = fullfile(gRadar.out_path,'rds','2019_Antarctica_TObas','raw_links');

run_preprocess = true;              % preprocess days not in the sheet
preprocess_cluster_type = 'debug';  % in this session, as Step 1 ran
redo_gps = false;                   % true: remake gps_bas_*.mat files that exist
max_nav_gap = 10;                   % s; longer gaps between fixes count as uncovered
min_nav_cover = 0.9;                % fraction; below this a segment has no usable gps file
run_records = true;                 % create missing records files
redo_records = false;               % true: recreate records files that exist

delete_old_files = true;            % delete products made with the old frames (see header)
make_frames = true;                 % false: keep the current frames files
frame_opts = struct();
frame_opts.turn_split = 'mid';      % 'mid', 'next' or 'prev' (see frames_straight_lines)
frame_opts.max_frame_m = 50e3;      % m; inf keeps each straight line whole
frame_opts.min_straight_m = 3000;   % m; shorter straight runs are not lines
frame_opts.min_turn_deg = 20;       % deg; smaller heading changes do not split a line
frame_opts.backup = false;          % no frames_<seg>_prev_*.mat copy

run_qlook = true;                   % false: reuse qlook/layerData made with the current frames

qlook_path = 'qlook_ndh';
sar_path = 'sar_ndh';
standard_path = 'standard_ndh';
music_path = 'music3D_ndh';
rx_adcs_use = 1:12;                 % receivers to use where available: wings 1-4, 9-12; belly 5-8
old_paths = {'qlook','layer','sar_phase_ndh','standard_phase_ndh'}; % deleted by the cleanup

%% Toolbox version compatibility (ct_* functions were renamed opr_* in 2025)
% =====================================================================
if exist('opr_set_params','file')
  set_params = @opr_set_params;
  filename_param = @opr_filename_param;
  filename_support = @opr_filename_support;
  filename_out = @opr_filename_out;
else
  set_params = @ct_set_params;
  filename_param = @ct_filename_param;
  filename_support = @ct_filename_support;
  filename_out = @ct_filename_out;
end


%% Cluster settings
% =====================================================================
param_override = [];
param_override.cluster.type = cluster_type;
param_override.cluster.max_time_per_job = 172800;
param_override.cluster.cpu_time_mult = 10;
param_override.cluster.mem_mult = 10;
param_override.cluster.mem_mult_mode = 'auto';
param_override.cluster.max_cpu_time_mode = 'truncate';
param_override.cluster.max_mem_mode = 'truncate';
param_override.cluster.stop_on_error = 0;
% Compile once (Stage H) so the binary carries the opr_ndh overrides
% (lever_arm, data_load); Stage I reuses it.
param_override.cluster.force_compile = 1;

%% Stage A: flight inventory
% =====================================================================
% Every <flight>_<Port|Star|Belly> folder under base_dir (file names only)
flights = pasin_flight_inventory(base_dir);
fprintf('%-6s %-8s %-17s %-17s %6s %6s %6s  %-28s %s\n','flight','day','start UTC','stop UTC', ...
  'Port','Star','Belly','receivers (all 5 wfs)','unrecognized');
for flight_idx = 1:length(flights)
  f = flights(flight_idx);
  fprintf('%-6s %-8s %-17s %-17s %6d %6d %6d  %-28s %s\n', f.name, f.date_str, ...
    datestr(f.start,'yyyy-mm-dd HH:MM'), datestr(f.stop,'yyyy-mm-dd HH:MM'), ...
    f.num_files.Port, f.num_files.Star, f.num_files.Belly, mat2str(f.adcs), strjoin(f.unknown,' '));
end

%% Stage B: preprocess days that are not in the parameter sheet yet
% =====================================================================
param_fn = filename_param(param_fn_name);
try
  params = read_param_xls(param_fn);
catch ME
  warning('read_param_xls(%s): %s. Treating the sheet as empty.', param_fn, ME.message);
  params = [];
end
if isempty(params) || isempty(params(1).day_seg)
  sheet_days = {};
else
  sheet_days = unique(cellfun(@(d) d(1:8),{params.day_seg},'UniformOutput',false));
end
new_days = setdiff(unique({flights.date_str}),sheet_days);
new_days = new_days(~cellfun(@isempty,regexp(strcat(new_days,'_'),day_seg_regexp,'once')));
fprintf('Days in the sheet: %s\nDays to preprocess: %s\n', strjoin(sheet_days,' '), strjoin(new_days,' '));

if run_preprocess && ~isempty(new_days)
  pparam = [];
  pparam.preprocess = [];
  pparam.preprocess.default = {};
  for day_idx = 1:length(new_days)
    day = new_days{day_idx};
    day_flights = flights(strcmp({flights.date_str},day));
    % Receivers recorded (all five waveforms) on every flight of the day
    day_adcs = rx_adcs_use;
    for f = day_flights
      day_adcs = intersect(day_adcs,f.adcs);
    end
    if ~all(ismember(1:4,day_adcs))
      warning('%s (%s): port receivers incomplete (%s); day skipped.', day, ...
        strjoin({day_flights.name},'+'), mat2str(day_adcs));
      continue;
    end
    day_boards = {'Port','Star'};
    if any(ismember(5:8,day_adcs))
      day_boards{end+1} = 'Belly';
    end
    list_idx = length(pparam.preprocess.default) + 1;
    pparam.preprocess.file{list_idx}.config_folder_name = '';
    if isscalar(day_flights)
      % One flight: read its raw folders directly. The board names are the
      % folder names as they are on disk (letter case varies: T11A_port,
      % T05A_star), with board_folder_name '%b'.
      f = day_flights;
      board = {'Port','Belly','Star'};
      folder_names = board;             % kept for boards with no folder (not mapped)
      for board_idx = 1:3
        if ~isempty(f.folders.(board{board_idx}))
          [base_dir_day,folder_names{board_idx}] = fileparts(f.folders.(board{board_idx}));
        end
      end
      pparam.preprocess.default{list_idx} = @() default_radar_params_2019_Antarctica_TObas_rds(day_adcs,folder_names);
      pparam.preprocess.file{list_idx}.base_dir = base_dir_day;
      pparam.preprocess.file{list_idx}.board_folder_name = '%b';
      fprintf('%s: flight %s, receivers %s -> %s\n', day, f.name, mat2str(day_adcs), ...
        fullfile(base_dir_day,strjoin(folder_names(ismember({'Port','Belly','Star'},day_boards)),' | ')));
    else
      % Several flights on one UTC day: preprocess names segments <day>_NN
      % and writes <day>.txt per dataset, so separate datasets for one day
      % would reuse segment names and overwrite each other's rows. Link each
      % board's files from all of the day's flights into one folder per day
      % and board (<links_dir>/<day>_<Port|Belly|Star>) and preprocess the day
      % as one dataset; it still splits segments at time gaps (max_time_gap
      % 10 s), so each flight becomes its own segment(s).
      for board = day_boards
        link_dir = fullfile(links_dir,[day '_' board{1}]);
        if ~exist(link_dir,'dir')
          mkdir(link_dir);
        end
        for f = day_flights
          src_dir = f.folders.(board{1});
          [status,msg] = system(sprintf('find "%s" -maxdepth 1 -name "*.mat" -exec ln -sf -t "%s" {} +', ...
            src_dir, link_dir));
          if status
            error('Linking %s into %s failed: %s', src_dir, link_dir, msg);
          end
        end
      end
      pparam.preprocess.default{list_idx} = @() default_radar_params_2019_Antarctica_TObas_rds(day_adcs);
      pparam.preprocess.file{list_idx}.base_dir = links_dir;
      pparam.preprocess.file{list_idx}.board_folder_name = [day '_%b'];
      fprintf('%s: flights %s (linked), receivers %s -> %s\n', day, ...
        strjoin({day_flights.name},'+'), mat2str(day_adcs), fullfile(links_dir,[day '_%b']));
    end
    pparam.preprocess.date_str{list_idx} = day;
  end

  if ~isempty(pparam.preprocess.default)
    pparam_override = [];
    pparam_override.season_name = '2019_Antarctica_TObas';
    pparam_override.preprocess.reuse_tmp_files = true;
    pparam_override.cluster.type = preprocess_cluster_type;
    pparam_override = merge_structs(gRadar,pparam_override);
    % preprocess prints its rows through read_param_xls_print_headers (opr_ndh
    % override); stop now if that cannot read the sheet's columns
    if isempty(read_param_xls_print_headers(param_fn,'cmd'))
      error('read_param_xls_print_headers reads no cmd columns from %s; check the opr_ndh override is on the path.', param_fn);
    end
    pparam_override.preprocess.param_fn = param_fn;
    ctrl_chain = preprocess(pparam,pparam_override);
    cluster_print_chain(ctrl_chain);
    ctrl_chain = cluster_run(ctrl_chain);

    % Add the new rows to the sheet (replacing rows of the same segment)
    txt_fns = cellfun(@(d) opr_filename_opr_tmp(struct('radar_name','rds', ...
      'season_name','2019_Antarctica_TObas'),'','param',[d '.txt']), ...
      pparam.preprocess.date_str,'UniformOutput',false);
    txt_fns = txt_fns(cellfun(@(fn) exist(fn,'file')==2,txt_fns));
    if isempty(txt_fns)
      error('preprocess wrote no parameter rows (opr_tmp/param/rds/2019_Antarctica_TObas/<day>.txt).');
    end
    param_txt_to_xls(txt_fns,param_fn);
  end
end

%% Parameters
% =====================================================================
params = read_param_xls(param_fn);
cmd_fields = {'cmd.records','cmd.frames','cmd.qlook','cmd.sar','cmd.array','cmd.generic'};
for cmd_idx = 1:length(cmd_fields)
  params = set_params(params,cmd_fields{cmd_idx},0);
end
params = set_params(params,'cmd.frms',[]);
params = set_params(params,'records.frames.mode',0);
sel_idxs = find(~cellfun(@isempty,regexp({params.day_seg},day_seg_regexp,'once')));
fprintf('Segments selected (%d): %s\n', length(sel_idxs), strjoin({params(sel_idxs).day_seg},' '));

%% Stage C: gps files from every BAS navigation file
% =====================================================================
% gps_bas_<name>.mat per Terapos_Grav_final/*.txt (pasin_make_gps)
gps_files = pasin_make_gps(nav_dir,'2019_Antarctica_TObas',redo_gps);

%% Stage D: match each segment to the gps file that covers it
% =====================================================================
% Segment span: time stamps of its first and last raw files (board 1), +20 s.
% Preference: an IMU file covering the whole span (no fix gap > max_nav_gap),
% then a GNSS-only one, then the file covering the largest fraction if it is
% at least min_nav_cover (warned). Segments with no such file are dropped.
fprintf('%-12s %-19s %-19s %-12s %s\n','segment','start UTC','stop UTC','gps file','covered');
keep = true(size(sel_idxs));
for sel = 1:length(sel_idxs)
  param_idx = sel_idxs(sel);
  [~,~,fns,file_idxs] = get_segment_file_list(params(param_idx),1);
  stamps = regexp(fns(file_idxs([1 end])),'_(\d{14})_','tokens','once');
  seg_t = (datenum({stamps{1}{1},stamps{2}{1}},'yyyymmddHHMMSS') - datenum(1970,1,1))*86400 + [0; 20];
  cover = zeros(1,length(gps_files));
  for gps_idx = 1:length(gps_files)
    utc = gps_files(gps_idx).utc(:);
    in_seg = utc >= seg_t(1)-1 & utc <= seg_t(2)+1;
    if sum(in_seg) < 2
      continue;
    end
    dt = diff([seg_t(1); utc(in_seg); seg_t(2)]);
    cover(gps_idx) = sum(dt(dt <= max_nav_gap))/diff(seg_t);
  end
  is_gnss = [gps_files.is_gnss];
  full = cover >= 0.999;
  choice = find(full & ~is_gnss,1);
  if isempty(choice)
    choice = find(full & is_gnss,1);
  end
  note = '';
  if isempty(choice)
    [best,choice] = max(cover);
    if isempty(best) || best < min_nav_cover
      warning('%s: no gps file covers it (best %.0f%%); segment dropped.', params(param_idx).day_seg, 100*max([0 best]));
      keep(sel) = false;
      continue;
    end
    note = ' PARTIAL';
    warning('%s: best gps file %s covers only %.1f%%.', params(param_idx).day_seg, gps_files(choice).name, 100*best);
  end
  params(param_idx).records.gps.fn = gps_files(choice).fn;
  fprintf('%-12s %-19s %-19s %-12s %.1f%%%s\n', params(param_idx).day_seg, ...
    datestr(epoch_to_datenum(seg_t(1)),'yyyy-mm-dd HH:MM:SS'), datestr(epoch_to_datenum(seg_t(2)),'yyyy-mm-dd HH:MM:SS'), ...
    gps_files(choice).name, 100*cover(choice), note);
end
sel_idxs = sel_idxs(keep);

%% Stage E: records for segments without a records file
% =====================================================================
% records_create runs in this session (master), one segment after another,
% with records.frames.mode 0 (frames come from Stage G below)
rec_params = params;
need_records = false(size(sel_idxs));
for sel = 1:length(sel_idxs)
  param_idx = sel_idxs(sel);
  records_fn = filename_support(params(param_idx),'','records');
  need_records(sel) = redo_records || ~exist(records_fn,'file');
  rec_params(param_idx).cmd.records = need_records(sel);
end
fprintf('Records to create (%d): %s\n', sum(need_records), strjoin({params(sel_idxs(need_records)).day_seg},' '));
if run_records && any(need_records)
  for param_idx = sel_idxs(need_records)
    try
      master(rec_params(param_idx),param_override);
    catch ME
      warning('%s: records_create failed (%s); segment dropped.', params(param_idx).day_seg, ME.message);
    end
  end
end
seg_idxs = [];
for param_idx = sel_idxs
  if exist(filename_support(params(param_idx),'','records'),'file')
    seg_idxs(end+1) = param_idx;
  else
    warning('%s: no records file; segment dropped.', params(param_idx).day_seg);
  end
end
fprintf('Segments to process (%d): %s\n', length(seg_idxs), strjoin({params(seg_idxs).day_seg},' '));

%% Image definitions
% =====================================================================
% Receivers: those in rx_adcs_use that the segment's records.data_map maps for
% the waveform (rows [mode subchannel wf adc]). sar computes every wf-adc
% pair either array run needs.
params = set_params(params,'qlook.out_path',qlook_path);
params = set_params(params,'sar.out_path',sar_path);
params = set_params(params,'sar.coord_path',sar_path);
params = set_params(params,'array.in_path',sar_path);
standard_imgs = cell(size(params));
music_imgs = cell(size(params));
for param_idx = seg_idxs
  wf_adc = cell2mat(reshape(params(param_idx).records.data_map,[],1));
  rx_wf1 = intersect(unique(wf_adc(wf_adc(:,3)==1,4)).', rx_adcs_use);
  rx_wf2 = intersect(unique(wf_adc(wf_adc(:,3)==2,4)).', rx_adcs_use);
  if isempty(rx_wf1) || isempty(rx_wf2)
    error('%s: no receivers mapped for wf 1 or wf 2 in records.data_map.', params(param_idx).day_seg);
  end
  params(param_idx).sar.imgs = {[ones(length(rx_wf1),1) rx_wf1(:)], [2*ones(length(rx_wf2),1) rx_wf2(:)]};
  standard_imgs{param_idx} = params(param_idx).sar.imgs;
  music_imgs{param_idx} = {[2*ones(length(rx_wf2),1) rx_wf2(:)]};
  if any(ismember(5:8,rx_wf2))
    belly_str = 'belly included';
  else
    belly_str = 'belly not mapped';
  end
  fprintf('%s receivers: wf 1 adc %s, wf 2 adc %s (%s)\n', params(param_idx).day_seg, ...
    mat2str(rx_wf1), mat2str(rx_wf2), belly_str);
end

%% Stage F: delete products made with earlier frames
% =====================================================================
if delete_old_files && ~run_qlook
  error('delete_old_files removes CSARP_layer (the surface), which only qlook remakes: set run_qlook = true.');
end
if delete_old_files
  for param_idx = seg_idxs
    tmp_param = merge_structs(gRadar,params(param_idx));
    day_seg = tmp_param.day_seg;
    out_paths = [old_paths, {qlook_path, sar_path, standard_path, music_path}];
    del_dirs = cellfun(@(p) filename_out(tmp_param,p), out_paths, 'UniformOutput', false);
    del_dirs{end+1} = filename_out(tmp_param,'qlook','qlook_tmp');
    del_dirs{end+1} = filename_out(tmp_param,qlook_path,'qlook_tmp');
    del_dirs{end+1} = filename_out(tmp_param,'standard_phase_ndh','array_tmp');
    del_dirs{end+1} = filename_out(tmp_param,standard_path,'array_tmp');
    del_dirs{end+1} = filename_out(tmp_param,music_path,'array_tmp');
    for dir_idx = 1:length(del_dirs)
      del_dir = del_dirs{dir_idx};
      % Only ever delete a folder named for this segment
      [~,del_name] = fileparts(del_dir);
      if ~strcmp(del_name,day_seg)
        error('Refusing to delete %s: not a %s segment folder.', del_dir, day_seg);
      end
      if exist(del_dir,'dir')
        fprintf('Deleting %s\n', del_dir);
        rmdir(del_dir,'s');
      end
    end
    frames_dir = fileparts(filename_support(tmp_param,'','frames'));
    old_frames = dir(fullfile(frames_dir,sprintf('frames_%s_prev_*.mat',day_seg)));
    for file_idx = 1:length(old_frames)
      fprintf('Deleting %s\n', fullfile(frames_dir,old_frames(file_idx).name));
      delete(fullfile(frames_dir,old_frames(file_idx).name));
    end
  end
end

%% Stage G: one frame per straight line
% =====================================================================
if make_frames
  for param_idx = seg_idxs
    frames_straight_lines(params(param_idx),merge_structs(gRadar,param_override),frame_opts);
  end
end

%% Stage H: qlook (blocks until finished)
% =====================================================================
if run_qlook
  qlook_params = params;
  for param_idx = seg_idxs
    qlook_params(param_idx).cmd.qlook = 1;
  end
  ctrl_chain = master(qlook_params,param_override);
  cluster_print_chain(ctrl_chain);
  [chain_fn,chain_id] = cluster_save_chain(ctrl_chain);
  ctrl_chain = cluster_run(ctrl_chain);
  % Same binary for Stage I
  param_override.cluster.force_compile = 0;
end

%% Stage I: SAR, standard array, MUSIC array (one chain per segment)
% =====================================================================
% sar() and array() called directly do not merge gRadar the way master()
% does in Stage H, so the cluster paths (cluster.data_location etc.) and
% out_path have to be in param_override already.
param_override = merge_structs(gRadar,param_override);
ctrl_chain = {};
for param_idx = seg_idxs
  param = params(param_idx);
  param.cmd.sar = 1;
  param.cmd.array = 1;

  % Standard: delay-and-sum beamforming at nadir with multilooking
  std_param = param;
  std_param.array.out_path = standard_path;
  std_param.array.method = 'standard';
  std_param.array.tomo_en = 0;
  std_param.array.imgs = standard_imgs{param_idx};
  std_param.array.img_comb = param.qlook.img_comb;
  std_param.array.Nsv = 1;
  std_param.array.theta_rng = [0 0];
  std_param.array.Nsrc = 1;
  std_param.array.bin_rng = 0;
  std_param.array.line_rng = -5:5;
  std_param.array.dbin = 1;
  std_param.array.dline = 6;
  std_param.array.DCM = struct('bin_rng',-3:3,'line_rng',-30:30);

  % MUSIC 3D: direction-of-arrival spectrum in every range bin
  music_param = param;
  music_param.array.out_path = music_path;
  music_param.array.method = 'music';
  music_param.array.tomo_en = 1;
  music_param.array.imgs = music_imgs{param_idx};
  music_param.array.img_comb = [];
  music_param.array.Nsv = 64;
  music_param.array.theta_rng = [0 0];
  music_param.array.Nsrc = 2;
  music_param.array.bin_rng = -1:1;
  music_param.array.line_rng = -5:5;
  music_param.array.dbin = 1;
  music_param.array.dline = 6;
  music_param.array.DCM = [];

  chain = sar(param,param_override);
  chain = cat(2,chain,array(std_param,param_override));
  chain = cat(2,chain,array(music_param,param_override));
  ctrl_chain{end+1} = chain;
end
cluster_print_chain(ctrl_chain);
[chain_fn,chain_id] = cluster_save_chain(ctrl_chain);
ctrl_chain = cluster_run(ctrl_chain);
