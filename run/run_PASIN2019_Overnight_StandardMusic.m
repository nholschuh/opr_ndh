% run_PASIN2019_Overnight_StandardMusic.m
%
% Overnight processing of every PASIN T09A/T10A segment (all frames) into a
% standard (beamformed, multilooked) product and a MUSIC 3D (tomographic)
% product, with frames rebuilt so that each straight flight line is one frame.
% Run after Steps 1-3 (records files must exist). One MATLAB session runs
% everything in order and blocks until the cluster jobs finish:
%
%   Cleanup  (delete_old_files) for each segment, deletes everything made with
%            the old 10 km frames, which the new frame numbering would leave
%            stale or which the cluster could take as already done:
%            CSARP_qlook, CSARP_layer (the surface; qlook remakes it), the Step 4
%            CSARP_sar_phase_ndh and CSARP_standard_phase_ndh, this script's own
%            output and temporary (CSARP_*_tmp) folders, and frames backups
%   Stage 0  frames_straight_lines: one frame per straight line plus its turns
%            (the old frames file is overwritten)
%   Stage 1  qlook of all frames -> CSARP_<qlook_path>, and the surface into
%            layerData. Must finish before Stage 2 is set up: sar() reads the
%            surface from layerData when it builds its coordinate file.
%   Stage 2  per segment, one chain run in series:
%            fk SAR -> CSARP_<sar_path>
%            array 'standard' -> CSARP_<standard_path>
%            array 'music', tomo_en -> CSARP_<music_path>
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
% (adc 5-8) wherever the parameter sheet maps it (records.data_map) for the
% segment. The 2019 sheet maps no belly boards (the belly array failed from
% T09 on), so T09A/T10A use the 8 wing channels.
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
day_seg_regexp = '^2019122[67]_';   % T09A 20191226_*, T10A 20191227_*
cluster_type = 'slurm';             % 'debug' to step through interactively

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

global gRadar;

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
% Compile once (Stage 1) so the binary carries the opr_ndh overrides
% (lever_arm, data_load); Stage 2 reuses it.
param_override.cluster.force_compile = 1;

%% Parameters: segments with records files
% =====================================================================
params = read_param_xls(filename_param(param_fn_name));
cmd_fields = {'cmd.records','cmd.frames','cmd.qlook','cmd.sar','cmd.array','cmd.generic'};
for cmd_idx = 1:length(cmd_fields)
  params = set_params(params,cmd_fields{cmd_idx},0);
end
params = set_params(params,'cmd.frms',[]);

seg_idxs = [];
for param_idx = 1:length(params)
  if isempty(regexp(params(param_idx).day_seg,day_seg_regexp,'once'))
    continue;
  end
  records_fn = filename_support(params(param_idx),'','records');
  if ~exist(records_fn,'file')
    warning('%s: no records file (%s), skipped. Run Step 3 for it first.', ...
      params(param_idx).day_seg, records_fn);
    continue;
  end
  seg_idxs(end+1) = param_idx;
end
fprintf('Segments: %s\n', strjoin({params(seg_idxs).day_seg},', '));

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

%% Cleanup: delete products made with the old frames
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

%% Stage 0: one frame per straight line
% =====================================================================
if make_frames
  for param_idx = seg_idxs
    frames_straight_lines(params(param_idx),merge_structs(gRadar,param_override),frame_opts);
  end
end

%% Stage 1: qlook (blocks until finished)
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
  % Same binary for Stage 2
  param_override.cluster.force_compile = 0;
end

%% Stage 2: SAR, standard array, MUSIC array (one chain per segment)
% =====================================================================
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
