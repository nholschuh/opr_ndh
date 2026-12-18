% run_PASIN2019_SurfaceCal_SarArray_Collate.m
%
% Follows run_PASIN2019_Overnight_StandardMusic (Stages A-H: records, frames,
% qlook) for the BAS PASIN-2 2019/20 data. Calibrates the system time delay
% and the ice surface, redoes qlook with it, then runs the SAR and the
% standard and MUSIC 3D arrays (the overnight script's Stage I), tracks the
% 2D ice bottom, and runs tomo.collate for the 3D bottom. One MATLAB session
% runs every stage in order and blocks until the cluster jobs finish.
%
% WHY. With Tsys = Tadc_adjust = 0 the transmit feedthrough sits at
% ~1.85-1.92 us instead of zero, and the qlook surface tracker (RDS_OIB
% profile, min_bin 1.6 us) locks onto it: Surface was a constant 1.846 us in
% the 2019 products. Everything downstream takes that surface or that time
% axis -- the SAR refraction (sar_task: perm_profile from the surface), the
% wf 1 / wf 2 switch in img_comb (4 us, which assumes zero at the start of
% transmit), the bottom tracker, and the DEM surface tomo.collate builds from
% the aircraft elevation.
%
% Stages (each switched on below):
%   1  time cal, measure: on the existing qlook (CSARP_<qlook_path>), find the
%      feedthrough peak in the wf 1 (1 us) and wf 2 (4 us) images, and track
%      the surface in the wf 1 image within +-surf_window of the REMA surface
%      predicted from the aircraft elevation (two layer_tracker passes:
%      'surface_dem' = REMA prediction, then 'surface' = the peak inside the
%      window, never earlier than the end of the wf 1 transmit)
%   2  time cal, estimate: Tadc_adjust for wf 1 = the value the qlook was
%      made with + median(REMA twtt - radar twtt), the correction
%      check_surface reports (radar twtt too large -> negative). The other
%      waveforms get the same value shifted so their feedthrough lines up
%      with wf 1's (align_wfs_on_feedthrough). Saved to cal_fn.
%   3  qlook again, with the calibrated Tadc_adjust
%   4  surface again on the new qlook (REMA window with zero offset now), and
%      the residual REMA - radar twtt must be within max_cal_residual
%   5  SAR -> CSARP_<sar_path>, array 'standard' -> CSARP_<standard_path>,
%      array 'music' tomo_en -> CSARP_<music_path>, as in the overnight
%      Stage I. Old outputs of these three (including sar_coord.mat, which
%      sar() does not rebuild when the surface changes) are deleted first.
%   6  2D bottom: layer_tracker Viterbi on the standard image -> 'bottom'
%   7  tomo.collate on the MUSIC images -> 3D bottom in CSARP_<surf_out_path>
%
% Tadc_adjust. Applied in memory to every selected segment. Rows in the
% parameter sheet whose Tadc_adjust is still zero take the value from
% cal_fn; if the sheet already has nonzero values, those are used and the
% estimate is skipped. To make it permanent, paste the printed values into
% the radar worksheet's Tadc_adjust columns (all five waveforms) and commit
% the sheet. With run_time_cal = false the script uses cal_fn, so a rerun
% after a failure in stage 5-7 does not re-estimate from the new qlook.
%
% Not estimated: the GPS time offset (check_surface's "GPS lag"). The surface
% is tracked at its peak, not its leading edge, so a residual bias of a
% fraction of the 77 ns range resolution remains.
%
% Requires: gRadar from the OPR startup on the machine with the data, the
% overnight script run through Stage H (records, frames, CSARP_<qlook_path>).
%
% Nick Holschuh / Claude, 2026-12-18
%
% See also: run_PASIN2019_Overnight_StandardMusic, run_music3D_collate_ThwaitesGrid,
%   run_check_surface, run_layer_tracker, layer_tracker, sar, array, tomo.collate

%% User Setup
% =====================================================================
param_fn_name = 'rds_param_2019_Antarctica_TObas.xlsx';
day_seg_regexp = '.*';              % e.g. '^2019122[67]_' for T09A/T10A only
cluster_type = 'slurm';             % 'debug' to step through interactively

run_time_cal = true;                % stages 1-2 (false: use cal_fn)
run_qlook = true;                   % stage 3
run_surface_track = true;           % stage 4
run_sar_array = true;               % stage 5
run_bottom_track = true;            % stage 6
run_collate = true;                 % stage 7
prefetch_dem = true;                % fetch REMA 10 m tiles serially before collate

% Product directories (CSARP_<name>), as in the overnight script
qlook_path = 'qlook_ndh';
sar_path = 'sar_ndh';
standard_path = 'standard_ndh';
music_path = 'music3D_ndh';
layer_path = 'layer';               % surface (and bottom) layers
surf_out_path = 'surfData_ndh';
rx_adcs_use = 1:12;                 % as in the overnight script

% Time calibration and surface tracking
ft_nominal = 1.88e-6;               % s, feedthrough peak with Tadc_adjust = 0
ft_search = 0.5e-6;                 % s, +- around the expected feedthrough
surf_window = 0.5e-6;               % s, +- around the REMA surface (75 m in air)
tx_guard = 1.3e-6;                  % s after the feedthrough: wf 1 (1 us) still transmitting
align_wfs_on_feedthrough = true;    % shift wf 2-5 so their feedthrough matches wf 1
max_cal_residual = 30e-9;           % s, stage 4 check (4.5 m in air)

% Bottom search starts this long after the surface (~250 m of ice)
bottom_min_after_surf = 3e-6;       % s

% layer_tracker asks for 11e-6*Nx*Nt s per task (layer_tracker.m), which
% leaves out the MATLAB runtime start-up and the layer/echogram loading. With
% the cluster-wide cpu_time_mult of 10 its jobs asked SLURM for ~1 min and
% were killed at the time limit (doubling on each retry was not enough), so
% the tracker passes get their own, larger multiplier.
tracker_cpu_time_mult = 100;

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
global gRadar;
if isempty(gRadar) || ~isfield(gRadar,'out_path')
  error('gRadar is not set. Run the OPR startup for this machine first.');
end
cal_fn = fullfile(gRadar.out_path,'rds','2019_Antarctica_TObas','Tadc_adjust_cal.mat');

param_override = [];
param_override.cluster.type = cluster_type;
param_override.cluster.max_time_per_job = 172800;
param_override.cluster.cpu_time_mult = 10;
param_override.cluster.mem_mult = 10;
param_override.cluster.mem_mult_mode = 'auto';
param_override.cluster.max_cpu_time_mode = 'truncate';
param_override.cluster.max_mem_mode = 'truncate';
param_override.cluster.stop_on_error = 0;
% Redo outputs that exist (qlook is rerun over the same frames with the new
% time axis); true would skip them
param_override.cluster.rerun_only = false;
% Compile once (first chain) so the binary carries the opr_ndh overrides
param_override.cluster.force_compile = 1;
% sar(), array(), layer_tracker() and tomo.collate() do not merge gRadar the
% way master() does, so the cluster paths have to be in param_override
param_override = merge_structs(gRadar,param_override);

%% Segments: records, frames and qlook present
% =====================================================================
params = read_param_xls(filename_param(param_fn_name),'','post');
seg_idxs = [];
for param_idx = 1:length(params)
  % Every stage off; each stage below switches on what it runs
  params(param_idx).cmd.generic = 0;
  params(param_idx).cmd.records = 0;
  params(param_idx).cmd.qlook = 0;
  params(param_idx).cmd.sar = 0;
  params(param_idx).cmd.array = 0;
  if isempty(params(param_idx).day_seg) || isempty(regexp(params(param_idx).day_seg,day_seg_regexp,'once'))
    continue;
  end
  tmp_param = merge_structs(params(param_idx),param_override);
  if ~exist(filename_support(tmp_param,'','records'),'file') || ~exist(filename_support(tmp_param,'','frames'),'file')
    fprintf('%s: no records or frames file; skipped.\n', params(param_idx).day_seg);
    continue;
  end
  if ~exist(filename_out(tmp_param,qlook_path),'dir')
    fprintf('%s: no %s output (overnight Stage H); skipped.\n', params(param_idx).day_seg, qlook_path);
    continue;
  end
  params(param_idx).cmd.generic = 1;
  params(param_idx).cmd.frms = [];
  seg_idxs(end+1) = param_idx;
end
if isempty(seg_idxs)
  error('No segments match %s with records, frames and %s.', day_seg_regexp, qlook_path);
end
fprintf('Segments (%d): %s\n', length(seg_idxs), strjoin({params(seg_idxs).day_seg},' '));

%% Image definitions (as in the overnight script)
% =====================================================================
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
end

surf_layer = struct('name','surface','source','layerdata','layerdata_source',layer_path,'existence_check',false);
dem_layer = struct('name','surface_dem','source','layerdata','layerdata_source',layer_path,'existence_check',false);
bottom_layer = struct('name','bottom','source','layerdata','layerdata_source',layer_path,'existence_check',false);
Nwf = length(params(seg_idxs(1)).radar.wfs);

%% Stages 1-2: system time delay from the surface against REMA
% =====================================================================
sheet_Tadc = zeros(length(seg_idxs),Nwf);
for sel = 1:length(seg_idxs)
  sheet_Tadc(sel,:) = [params(seg_idxs(sel)).radar.wfs.Tadc_adjust];
end
sheet_calibrated = any(sheet_Tadc(:) ~= 0);
if sheet_calibrated
  fprintf('The sheet already has nonzero Tadc_adjust; using it (no estimate, %s not used).\n', cal_fn);
  run_time_cal = false;
end

if run_time_cal
  % Tadc_adjust each image of the existing qlook was made with (wf 1, wf 2)
  qlook_param = merge_structs(params(seg_idxs(1)),param_override);
  tmp = load(echo_filename(qlook_param,qlook_path,1,1),'param_qlook');
  Tadc_q = [tmp.param_qlook.radar.wfs.Tadc_adjust];

  % Feedthrough in each qlook image, per segment
  ft = nan(length(seg_idxs),2);
  for sel = 1:length(seg_idxs)
    param = merge_structs(params(seg_idxs(sel)),param_override);
    for img = 1:2
      ft(sel,img) = measure_feedthrough(param,qlook_path,img,ft_nominal+Tadc_q(img)+[-1 1]*ft_search);
    end
    fprintf('%s: feedthrough %.3f us (wf 1), %.3f us (wf 2)\n', param.day_seg, ft(sel,1)*1e6, ft(sel,2)*1e6);
  end

  % Surface in the wf 1 image: REMA window around a zero at the feedthrough
  cal_ok = surface_track_window(params,seg_idxs,param_override,qlook_path,layer_path, ...
    ft(:,1),ft(:,1)+tx_guard,surf_window,dem_layer,tracker_cpu_time_mult);
  param_override.cluster.force_compile = 0;
  if ~any(cal_ok)
    error('The surface tracker failed for every segment; see the cluster_print commands above.');
  end

  % REMA - radar twtt, from the points the tracker found inside the window,
  % in the segments whose surface was re-tracked
  err = surface_residual(params,seg_idxs(cal_ok),param_override,surf_layer,dem_layer,ft(cal_ok,1),surf_window);

  % Calibrated Tadc_adjust: wf 1 from the surface; wf 2-5 aligned on the
  % feedthrough (wf 3 is wf 2's pair; the starboard wf 4/5 are not in qlook
  % and are taken to share wf 2's timing)
  Tadc_cal = Tadc_q(1:Nwf) + err;
  if align_wfs_on_feedthrough
    Tadc_cal(2:Nwf) = Tadc_cal(1) + median(ft(:,1)-ft(:,2)) + (Tadc_q(2)-Tadc_q(1));
  end
  cal_info = struct('day_segs',{{params(seg_idxs).day_seg}},'ft',ft,'Tadc_q',Tadc_q,'err',err,'date',datestr(now));
  save(cal_fn,'Tadc_cal','cal_info');
  fprintf('Saved %s\n', cal_fn);
end

% Apply: sheet values if calibrated, otherwise cal_fn
if ~sheet_calibrated
  if ~exist(cal_fn,'file')
    error('No time calibration in the sheet or in %s: set run_time_cal = true.', cal_fn);
  end
  load(cal_fn,'Tadc_cal');
  for param_idx = seg_idxs
    for wf = 1:Nwf
      params(param_idx).radar.wfs(wf).Tadc_adjust = Tadc_cal(wf);
    end
  end
  fprintf('Tadc_adjust (radar worksheet, wf 1-%d): %s\n', Nwf, sprintf('%.4g ',Tadc_cal));
end

%% Stage 3: qlook with the calibrated time delay
% =====================================================================
if run_qlook
  qlook_params = params;
  for param_idx = seg_idxs
    qlook_params(param_idx).cmd.qlook = 1;
  end
  ctrl_chain = master(qlook_params,param_override);
  if ~all(run_chains(ctrl_chain,'qlook'))
    % Segments with missing frames fail the surface tracking in stage 4 and
    % are dropped there
    warning('Some qlook tasks failed (see above); their segments will drop out in stage 4.');
  end
  param_override.cluster.force_compile = 0;
end

%% Stage 4: surface on the calibrated qlook, and the residual
% =====================================================================
if run_surface_track
  qlook_param = merge_structs(params(seg_idxs(1)),param_override);
  tmp = load(echo_filename(qlook_param,qlook_path,1,1),'param_qlook');
  Tadc_q = [tmp.param_qlook.radar.wfs.Tadc_adjust];
  if abs(Tadc_q(1) - params(seg_idxs(1)).radar.wfs(1).Tadc_adjust) > 1e-12
    error('%s was made with Tadc_adjust %.4g, not the calibrated %.4g: run stage 3 (qlook) first.', ...
      qlook_path, Tadc_q(1), params(seg_idxs(1)).radar.wfs(1).Tadc_adjust);
  end
  ft_new = nan(length(seg_idxs),1);
  for sel = 1:length(seg_idxs)
    param = merge_structs(params(seg_idxs(sel)),param_override);
    % Where the feedthrough should be now: nominal, moved by the calibration
    ft_new(sel) = measure_feedthrough(param,qlook_path,1,ft_nominal+Tadc_q(1)+[-1 1]*ft_search);
    fprintf('%s: feedthrough now %.3f us (wf 1)\n', param.day_seg, ft_new(sel)*1e6);
  end
  % Zero time is now the start of transmit, so the REMA window has no offset
  surf_ok = surface_track_window(params,seg_idxs,param_override,qlook_path,layer_path, ...
    zeros(size(ft_new)),ft_new+tx_guard,surf_window,dem_layer,tracker_cpu_time_mult);
  param_override.cluster.force_compile = 0;
  if ~any(surf_ok)
    error('The surface tracker failed for every segment; see the cluster_print commands above.');
  end
  if ~all(surf_ok)
    % Their surface is still qlook's (the feedthrough): no SAR on it
    warning('Surface not re-tracked, dropped from the SAR, bottom and collate stages: %s', ...
      strjoin({params(seg_idxs(~surf_ok)).day_seg},' '));
  end
  seg_idxs = seg_idxs(surf_ok);
  ft_new = ft_new(surf_ok);
  residual = surface_residual(params,seg_idxs,param_override,surf_layer,dem_layer,zeros(size(ft_new)),surf_window);
  if abs(residual) > max_cal_residual
    error('Surface residual after calibration is %.1f ns (limit %.0f ns): rerun the time cal (stages 1-3).', ...
      residual*1e9, max_cal_residual*1e9);
  end
end

%% Stage 5: SAR, standard array, MUSIC array (one chain per segment)
% =====================================================================
if run_sar_array
  % Delete the earlier outputs: they were made with the feedthrough surface
  % and the old time axis, and sar() reuses sar_coord.mat whatever the surface
  for param_idx = seg_idxs
    tmp_param = merge_structs(params(param_idx),param_override);
    day_seg = tmp_param.day_seg;
    del_dirs = cellfun(@(p) filename_out(tmp_param,p), {sar_path, standard_path, music_path}, 'UniformOutput', false);
    del_dirs{end+1} = filename_out(tmp_param,standard_path,'array_tmp');
    del_dirs{end+1} = filename_out(tmp_param,music_path,'array_tmp');
    for dir_idx = 1:length(del_dirs)
      [~,del_name] = fileparts(del_dirs{dir_idx});
      if ~strcmp(del_name,day_seg)
        error('Refusing to delete %s: not a %s segment folder.', del_dirs{dir_idx}, day_seg);
      end
      if exist(del_dirs{dir_idx},'dir')
        fprintf('Deleting %s\n', del_dirs{dir_idx});
        rmdir(del_dirs{dir_idx},'s');
      end
    end
  end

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
  chain_ok = run_chains(ctrl_chain,'SAR/array');
  param_override.cluster.force_compile = 0;
  if ~all(chain_ok)
    warning('SAR/array failed, dropped from the bottom and collate stages: %s', ...
      strjoin({params(seg_idxs(~chain_ok)).day_seg},' '));
  end
  seg_idxs = seg_idxs(chain_ok);
end

%% Stage 6: 2D bottom (Viterbi) from the standard image
% =====================================================================
if run_bottom_track
  lt_override = param_override;
  lt_override.cluster.cpu_time_mult = tracker_cpu_time_mult;
  lt_override.layer_tracker = [];
  lt_override.layer_tracker.echogram_source = standard_path;
  lt_override.layer_tracker.echogram_img = 0;          % combined wf 1/wf 2 image
  lt_override.layer_tracker.layer_params = struct('layerdata_source',layer_path);
  lt_override.layer_tracker.block_size_frms = 1;
  lt_override.layer_tracker.track_per_task = inf;
  % jpg of every tracked frame (under CSARP_layer_tracker_tmp) to check the
  % picks, and fix them in imb.picker, before collate
  lt_override.layer_tracker.debug_plots = {'tracked_images'};

  % run_layer_tracker 'RDS: Viterbi bottom' settings; ice mask off (no rock
  % along these lines) and crossovers off (they need the OPS database)
  track = [];
  track.en = true;
  track.method = 'viterbi';
  track.layer_names = {'bottom'};
  track.min_bin = merge_structs(surf_layer,struct('eval',struct('cmd','s = s + es.dt;','dt',bottom_min_after_surf)));
  track.crossover.en = false;
  track.ice_mask.en = false;
  track.init.dem_layer = surf_layer;                   % mdata.Surface for the suppression terms
  track.init.method = 'nan';
  track.init.max_diff = inf;
  track.viterbi.transition_weight = 1;                 % larger -> smoother
  track.viterbi.gt_cutoff = 50;
  track.surf_suppress.eval_cmd = '6*log2(time/surf) - 15*max(0,1 - abs(time-surf)/2e-6);';
  track.mult_suppress.en = true;
  track.detrend = [];
  track.filter_trim = [0 120];
  track.norm.scale = [-40 90];
  track.xcorr = echo_xcorr_profile('short_unitstep');
  lt_override.layer_tracker.track = {track};

  ctrl_chain = {};
  for param_idx = seg_idxs
    ctrl_chain{end+1} = layer_tracker(params(param_idx),lt_override);
  end
  chain_ok = run_chains(ctrl_chain,'bottom');
  if ~all(chain_ok)
    warning('Bottom tracking failed, dropped from collate: %s', strjoin({params(seg_idxs(~chain_ok)).day_seg},' '));
  end
  seg_idxs = seg_idxs(chain_ok);
end

%% tomo.collate settings
% =====================================================================
% As run_music3D_collate_ThwaitesGrid (2009), with one MUSIC image (wf 2)
for param_idx = seg_idxs
  params(param_idx).array.imgs = music_imgs{param_idx};   % fuse_images reads Tpd from these
  params(param_idx).array.img_comb = [];
  params(param_idx).array.in_path = music_path;
  params(param_idx).array.out_path = music_path;
end
tomo_collate = [];
tomo_collate.in_path = music_path;        % array output; the fused image is written here too
tomo_collate.surf_out_path = surf_out_path;
tomo_collate.imgs = {1};                  % one image, nothing to fuse vertically
tomo_collate.img_comb = [];
tomo_collate.fuse_columns = {[]};
tomo_collate.sv_cal_fn = '';
tomo_collate.ice_mask_fn = '';
tomo_collate.dem_guard = 16e3;            % m, DEM search region around the line
tomo_collate.dem_per_slice_guard = 2500;  % m, around each slice
tomo_collate.ground_based_flag = false;
tomo_collate.bounds_relative = [3 2 0 0]; % DOA bins/slices trimmed [top bottom left right]
tomo_collate.layer_params = [surf_layer bottom_layer];   % surface first, then bottom
tomo_collate.surfData_mode = 'overwrite';
tomo_collate.surfdata_cmds = [];
tomo_collate.surfdata_cmds(end+1).cmd = 'trws';
tomo_collate.surfdata_cmds(end).surf_names = {'bottom trws','bottom'};
tomo_collate.surfdata_cmds(end).visible = true;
tomo_collate.fuse_images_flag = true;
tomo_collate.add_icemask_surfacedem_flag = true;
tomo_collate.create_surfData_flag = true;
param_override.tomo_collate = tomo_collate;

%% Both layers in every frame (tomo.track_surface errors mid-task otherwise)
% =====================================================================
if run_collate
  layers_ok = true(size(seg_idxs));
  for sel = 1:length(seg_idxs)
    param = merge_structs(params(seg_idxs(sel)),param_override);
    frames = frames_load(param);
    for frm = 1:length(frames.frame_idxs)
      chk_param = param;
      chk_param.cmd.frms = frm;
      layers = opsLoadLayers(chk_param,tomo_collate.layer_params);
      for lay_idx = 1:length(layers)
        if ~any(isfinite(layers(lay_idx).twtt))
          fprintf('%s_%03d: layer "%s" has no finite twtt in CSARP_%s\n', ...
            param.day_seg, frm, tomo_collate.layer_params(lay_idx).name, layer_path);
          layers_ok(sel) = false;
        end
      end
    end
    if layers_ok(sel)
      fprintf('%s: surface and bottom present in all %d frames\n', param.day_seg, length(frames.frame_idxs));
    end
  end
  if ~all(layers_ok)
    warning('Missing layers, dropped from collate: %s', strjoin({params(seg_idxs(~layers_ok)).day_seg},' '));
  end
  seg_idxs = seg_idxs(layers_ok);
end

%% Pre-fetch the REMA 10 m tiles collate needs (serially)
% =====================================================================
% Parallel collate tasks sharing a tile race in the download/untar and die
if run_collate && prefetch_dem
  physical_constants;
  global gdem;
  if isempty(gdem) || ~isa(gdem,'dem_class') || ~isvalid(gdem)
    gdem = dem_class(merge_structs(params(seg_idxs(1)),param_override),10);
  end
  gdem.set_res(10);
  for param_idx = seg_idxs
    param = merge_structs(params(param_idx),param_override);
    records = records_load(param);
    dec_idxs = round(linspace(1,length(records.lat),min(length(records.lat),2000)));
    [latb,lonb] = bufferm(records.lat(dec_idxs),records.lon(dec_idxs), ...
      tomo_collate.dem_guard/WGS84.semimajor*180/pi);
    fprintf('Pre-fetching surface DEM tiles for %s (%s)\n', param.day_seg, datestr(now));
    gdem.set_vector(latb,lonb,sprintf('prefetch:%s',param.day_seg));
    gdem.get_vector_mosaic(100);
  end
end

%% Stage 7: tomo.collate -> 3D bottom
% =====================================================================
if run_collate
  ctrl_chain = {};
  for param_idx = seg_idxs
    ctrl_chain{end+1} = tomo.collate(params(param_idx),param_override);
  end
  chain_ok = run_chains(ctrl_chain,'collate');
  fprintf('collate succeeded for %d of %d segments\n', sum(chain_ok), length(chain_ok));
end

if ~sheet_calibrated
  fprintf('\nTo make the time calibration permanent, set Tadc_adjust in the radar worksheet\n');
  fprintf('(wf 1-%d) to: %s\nand commit the sheet.\n', Nwf, sprintf('%.4g ',Tadc_cal));
end


%% Local functions
% =====================================================================
function ft = measure_feedthrough(param,qlook_path,img,search)
% Feedthrough peak (s) in a qlook image: the peak of the frame-mean power
% inside search = [t0 t1], sub-sample by a parabola in dB, median of the
% first, middle and last frames
frames = frames_load(param);
Nfrm = length(frames.frame_idxs);
frms = unique([1 max(1,round(Nfrm/2)) Nfrm]);
ft_frm = nan(size(frms));
for idx = 1:length(frms)
  fn = echo_filename(param,qlook_path,frms(idx),img);
  if ~exist(fn,'file')
    continue;
  end
  mdata = load(fn,'Data','Time');
  pwr = 10*log10(mean(mdata.Data,2));
  bins = find(mdata.Time >= search(1) & mdata.Time <= search(2));
  [~,pk] = max(pwr(bins));
  pk = bins(pk);
  if pk > 1 && pk < length(pwr)
    p = pwr(pk+(-1:1));
    shift = 0.5*(p(1)-p(3))/(p(1)-2*p(2)+p(3));
  else
    shift = 0;
  end
  ft_frm(idx) = mdata.Time(pk) + shift*(mdata.Time(2)-mdata.Time(1));
end
if all(isnan(ft_frm))
  error('%s: no %s image %d files to measure the feedthrough in.', param.day_seg, qlook_path, img);
end
ft = median(ft_frm,'omitnan');
end

function seg_ok = surface_track_window(params,seg_idxs,param_override,qlook_path,layer_path,dem_offset,tmin,surf_window,dem_layer,cpu_time_mult)
% Two layer_tracker passes on the wf 1 qlook image (img 1) of each segment:
%   1. 'surface_dem': the REMA (500 m) surface from the aircraft elevation,
%      plus dem_offset (the time of zero range in this image)
%   2. 'surface': the power peak within +-surf_window of 'surface_dem', and
%      not before tmin (end of the wf 1 transmit); a pick at the window edge
%      is replaced by 'surface_dem'
% seg_ok: true for the segments where both passes succeeded. A failed task
% stops its segment's combine stage, so its layers are left as they were.
lt_override = param_override;
lt_override.cluster.cpu_time_mult = cpu_time_mult;
lt_override.layer_tracker = [];
lt_override.layer_tracker.echogram_source = qlook_path;
lt_override.layer_tracker.echogram_img = 1;
lt_override.layer_tracker.layer_params = struct('layerdata_source',layer_path);
lt_override.layer_tracker.block_size_frms = 1;
lt_override.layer_tracker.track_per_task = inf;

seg_ok = true(1,length(seg_idxs));
for pass = 1:2
  ctrl_chain = {};
  chain_sel = [];
  for sel = find(seg_ok)
    track = [];
    track.en = true;
    track.max_rng = [0 0];
    track.medfilt = [];
    if pass == 1
      % run_layer_tracker 'RDS: Surface tracking (DEM)'
      track.layer_names = {'surface_dem'};
      track.init.method = 'dem';
      track.init.dem_offset = dem_offset(sel);
      track.init.dem_layer = [];
      track.init.max_diff = 0;
      track.init.max_diff_method = 'merge_vectors';
      track.method = '';
      lt_override.layer_tracker.debug_plots = {};
    else
      track.layer_names = {'surface'};
      track.method = 'max';
      track.filter = [1 5];
      track.min_bin = merge_structs(dem_layer,struct('eval',struct('cmd','s = max(s - es.w, es.tmin);', ...
        'w',surf_window,'tmin',tmin(sel))));
      track.max_bin = merge_structs(dem_layer,struct('eval',struct('cmd','s = s + es.w;','w',surf_window)));
      track.init.method = 'nan';
      track.init.dem_layer = dem_layer;
      track.init.max_diff = 0.9*surf_window;
      track.init.max_diff_method = 'merge_vectors';
      lt_override.layer_tracker.debug_plots = {'tracked_images'};
    end
    lt_override.layer_tracker.track = {track};
    ctrl_chain{end+1} = layer_tracker(params(seg_idxs(sel)),lt_override); %#ok<AGROW>
    chain_sel(end+1) = sel; %#ok<AGROW>
  end
  if isempty(ctrl_chain)
    break;
  end
  chain_ok = run_chains(ctrl_chain,sprintf('surface pass %d',pass));
  seg_ok(chain_sel(~chain_ok)) = false;
  lt_override.cluster.force_compile = 0;
end
end

function chain_ok = run_chains(ctrl_chain,label)
% Prints, saves and runs the chains (blocks until done). chain_ok(k) is true
% when every stage of chain k succeeded; for the others, prints the failed
% batch and the error of each failed task (from out/out_<task>.mat, or the
% end of error/error_<task>*.txt when the task left no output). cluster_print
% on a reloaded batch shows nothing, because cluster_get_batch restarts
% error_mask at zero once the jobs have left the queue.
cluster_print_chain(ctrl_chain);
cluster_save_chain(ctrl_chain);
ctrl_chain = cluster_run(ctrl_chain);
chain_ok = reshape(cluster_chain_stage(ctrl_chain) == inf,1,[]);
for chain = find(~chain_ok)
  for stage = 1:numel(ctrl_chain{chain})
    ctrl = ctrl_chain{chain}{stage};
    if any(ctrl.error_mask)
      task_ids = find(ctrl.error_mask(:).');
      fprintf('%s: chain %d failed in batch %d (%s), tasks %s\n', ...
        label, chain, ctrl.batch_id, ctrl.batch_dir, mat2str(task_ids));
      for task_id = task_ids
        fprintf('  task %d (error_mask %d): ', task_id, ctrl.error_mask(task_id));
        out_fn = fullfile(ctrl.out_fn_dir,sprintf('out_%d.mat',task_id));
        errorstruct = [];
        if exist(out_fn,'file')
          tmp = load(out_fn);
          if isfield(tmp,'errorstruct')
            errorstruct = tmp.errorstruct;
          end
        end
        if ~isempty(errorstruct)
          fprintf('%s\n', errorstruct.message);
          for stack_idx = 1:min(4,length(errorstruct.stack))
            fprintf('    %s: %d\n', errorstruct.stack(stack_idx).name, errorstruct.stack(stack_idx).line);
          end
        else
          err_fns = dir(fullfile(ctrl.error_fn_dir,sprintf('error_%d*.txt',task_id)));
          if isempty(err_fns)
            fprintf('no errorstruct or error file (see %s)\n', ctrl.stdout_fn_dir);
          else
            txt = fileread(fullfile(err_fns(end).folder,err_fns(end).name));
            fprintf('%s\n', strtrim(txt(max(1,end-600):end)));
          end
        end
      end
      break;
    end
  end
end
end

function err = surface_residual(params,seg_idxs,param_override,surf_layer,dem_layer,dem_offset,surf_window)
% Median of (REMA twtt - radar twtt) over all segments, the correction to add
% to Tadc_adjust. Uses only the picks the tracker made inside the window
% (those replaced by 'surface_dem' are equal to it and are left out).
all_err = [];
all_dev = [];
for sel = 1:length(seg_idxs)
  param = merge_structs(params(seg_idxs(sel)),param_override);
  layers = opsLoadLayers(param,[surf_layer dem_layer]);
  radar = layers(1).twtt;
  dem = interp1(layers(2).gps_time,layers(2).twtt,layers(1).gps_time);
  ok = isfinite(radar) & isfinite(dem);
  picked = ok & abs(radar - dem) > 1e-9;
  seg_err = (dem(picked) - dem_offset(sel)) - radar(picked);
  edge = mean(abs(radar(picked) - dem(picked)) > 0.8*surf_window);
  fprintf('%s: REMA - radar %.1f ns median, %.1f ns IQR, %.0f%% picked, %.0f%% of picks near the window edge\n', ...
    param.day_seg, median(seg_err)*1e9, iqr(seg_err)*1e9, 100*sum(picked)/max(1,sum(ok)), 100*edge);
  all_err = [all_err; seg_err(:)]; %#ok<AGROW>
  all_dev = [all_dev; reshape(radar(picked) - dem(picked),[],1)]; %#ok<AGROW>
end
if numel(all_err) < 1000
  error('Only %d surface picks inside the REMA window: widen surf_window or check the qlook.', numel(all_err));
end
err = median(all_err);
fprintf('All segments: REMA - radar %.1f ns median (%d picks)\n', err*1e9, numel(all_err));
% Picks outside the window were not made by the windowed tracker: the
% surface layer is still an older one (e.g. qlook's feedthrough lock).
% Picks piled at the window edges mean the surface is outside the window.
if median(abs(all_dev)) > 1.05*surf_window
  error(['Surface picks sit %.0f ns from the REMA window centre, outside the +-%.0f ns window: ' ...
    'the surface layer was not re-tracked (check the layer_tracker errors).'], ...
    median(abs(all_dev))*1e9, surf_window*1e9);
elseif median(abs(all_dev)) > 0.6*surf_window
  error('Surface picks sit %.0f ns from the REMA window centre (window +-%.0f ns): widen surf_window.', ...
    median(abs(all_dev))*1e9, surf_window*1e9);
end
end
