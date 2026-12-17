% run_PASIN2019_Step4_SarArray.m
%
% Phase-preserving fk SAR + 'standardphase' array processing of the PASIN
% T09A/T10A frames that pass within near_dist of the GHOST ApRES line, for
% delay-doppler layer-slope estimation (ndh.delay_doppler, center_freq=150e6).
%
% Two co-polarized images per frame, kept separate (array.img_comb = []):
%   img 1: port tx (wf 2/3 zero-pi pair) -> port rx adc 1:4       (HH, OPR convention)
%   img 2: starboard tx (wf 4/5)         -> starboard rx adc 9:12 (VV)
% Each is the coherent sum of four elements of one wing. Along the ApRES line
% the aircraft flew 330-500 m above the surface (BAS terrain clearance), so the
% 4 us transmit window, during which same-wing reception sees feedthrough, ends
% within ~100 m below the ice surface, above the 0.06H (~150 m) top of the
% ApRES fitting window.
%
% Known 2019 issue (OPR wiki, 2019 Antarctica TObas RDS): individual ADCs slip by
% one 120 MHz sample at unpredictable times during a flight, a 90 deg phase step
% at 150 MHz. A slip on one of four channels changes the phase of the 4-element
% sum by ~18 deg and its amplitude by ~2 dB from that record on; a delay-doppler
% window that straddles it gets a small phase step, which broadens the Doppler
% peak slightly without moving it. Arenas Pingarron's collate_feedthrough_equal
% (origin/apingarron_sta, not in origin/main) tracks and removes these slips via
% param.radar.wfs(wf).time_var_feedthrough; not used here.
%
% Output: gRadar.out_path/rds/2019_Antarctica_TObas/CSARP_standard_phase_ndh/
%         Data_img_01_<seg>_<frm>.mat (HH), Data_img_02_<seg>_<frm>.mat (VV),
%         complex, 1 m trace spacing, ~10,000 traces x ~3,000 samples, ~0.25 GB each.
%
% Nick Holschuh / Claude, 2026-12-17

%% User Setup
% =====================================================================
param_fn_name = 'rds_param_2019_Antarctica_TObas.xlsx';
day_seg_regexp = '^2019122[67]_';
cluster_type = 'slurm';

sigma_x = 1;                % m; unaliased layer slopes up to ~16 deg at 150 MHz
sar_path = 'sar_phase_ndh';
array_path = 'standard_phase_ndh';

% ApRES Line 05: G1-21-05 (downstream end) to ~70 km upstream [lat lon]
apres_line_ll = [-76.00219103 -107.571318; -76.62784796 -107.941881];
near_dist = 2000;           % m; frames with any record this close to the line

%% Toolbox version compatibility (ct_* functions were renamed opr_* in 2025)
% =====================================================================
if exist('opr_set_params','file')
  set_params = @opr_set_params;
  filename_param = @opr_filename_param;
else
  set_params = @ct_set_params;
  filename_param = @ct_filename_param;
end

%% Pick the frames near the ApRES line
% =====================================================================
params = read_param_xls(filename_param(param_fn_name));
cmd_fields = {'cmd.records','cmd.frames','cmd.qlook','cmd.sar','cmd.array','cmd.generic'};
for cmd_idx = 1:length(cmd_fields)
  params = set_params(params,cmd_fields{cmd_idx},0);
end

% Local flat-earth frame centred on the line (error <1% over 70 km at 76 S)
lat0 = mean(apres_line_ll(:,1));
lon0 = mean(apres_line_ll(:,2));
m_per_deg_lat = 111132.954 - 559.822*cosd(2*lat0);
m_per_deg_lon = 111412.84*cosd(lat0);
line_e = (apres_line_ll(:,2)-lon0)*m_per_deg_lon;
line_n = (apres_line_ll(:,1)-lat0)*m_per_deg_lat;
line_len = hypot(diff(line_e),diff(line_n));
line_dir = [diff(line_e) diff(line_n)]/line_len;

for param_idx = 1:length(params)
  if isempty(regexp(params(param_idx).day_seg,day_seg_regexp,'once'))
    continue;
  end
  records = records_load(params(param_idx),'lat','lon');
  frames = frames_load(params(param_idx));
  rec_e = (records.lon-lon0)*m_per_deg_lon;
  rec_n = (records.lat-lat0)*m_per_deg_lat;
  u = (rec_e-line_e(1))*line_dir(1) + (rec_n-line_n(1))*line_dir(2);
  v = -(rec_e-line_e(1))*line_dir(2) + (rec_n-line_n(1))*line_dir(1);
  near_recs = find(abs(v) < near_dist & u > -near_dist & u < line_len+near_dist);
  if isempty(near_recs)
    fprintf('%s: no records within %d m of the ApRES line\n', params(param_idx).day_seg, near_dist);
    continue;
  end
  frame_edges = [frames.frame_idxs(:).' length(records.lat)+1];
  frms = unique(discretize(near_recs,frame_edges));
  frms = frms(~isnan(frms));
  fprintf('%s: %d records within %d m, u = %.1f to %.1f km along the line, frames %s\n', ...
    params(param_idx).day_seg, length(near_recs), near_dist, ...
    min(u(near_recs))/1e3, max(u(near_recs))/1e3, mat2str(frms));
  params(param_idx).cmd.sar = 1;
  params(param_idx).cmd.array = 1;
  params(param_idx).cmd.frms = frms;
end

%% SAR: fk, 1 m output spacing, separate output path
% =====================================================================
% imgs, mocomp, start_eps and chunk_len come from the spreadsheet (defaults file).
params = set_params(params,'sar.out_path',sar_path);
params = set_params(params,'sar.coord_path',sar_path);
params = set_params(params,'sar.sigma_x',sigma_x);
params = set_params(params,'sar.sub_aperture_steering',0);

%% Array: coherent channel sum that keeps phase; no multilook or decimation
% =====================================================================
params = set_params(params,'array.in_path',sar_path);
params = set_params(params,'array.out_path',array_path);
params = set_params(params,'array.method','standardphase');
params = set_params(params,'array.tomo_en',0);
params = set_params(params,'array.bin_rng',0);
params = set_params(params,'array.line_rng',0);
params = set_params(params,'array.dbin',1);
params = set_params(params,'array.dline',1);
params = set_params(params,'array.ft_over_sample',1);
params = set_params(params,'array.img_comb',[]);

%% Run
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
% Recompile once so the cluster binary carries the opr_ndh lever_arm.m
% (see opr_ndh/STARTUP_SETUP.md, "Cluster jobs"); set to 0 afterwards.
param_override.cluster.force_compile = 1;

ctrl_chain = master(params,param_override);
cluster_print_chain(ctrl_chain);
[chain_fn,chain_id] = cluster_save_chain(ctrl_chain);
ctrl_chain = cluster_run(ctrl_chain);
