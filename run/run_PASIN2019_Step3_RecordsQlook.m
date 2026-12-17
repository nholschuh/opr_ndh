% run_PASIN2019_Step3_RecordsQlook.m
%
% Records, frames and qlook for the PASIN T09A/T10A segments. Run after
%   - run_PASIN2019_Step1_Preprocess.m, with its rows pasted into
%     opr_params_ndh/rds_param_2019_Antarctica_TObas.xlsx,
%   - run_PASIN2019_Step2_GPS.m.
% records_create needs the opr_ndh lever_arm.m (2019_Antarctica_TObas rds).
%
% records_create runs immediately inside master and, with records.frames.mode
% = 2, autogenerates 10 km frames after it (mode 0, the 2019 default, makes no
% frames). Segments whose records file already exists skip records_create
% (unless redo_records is true), and any of those without a frames file get
% their frames made here before master. qlook is queued on the cluster. qlook tracks the surface into layerData, which the fk SAR in
% Step 4 reads. Look at the qlook echograms before Step 4: the surface should
% be continuous, the bed near 2000-2550 m along the ApRES line, and internal
% layers visible in the 4 us image.
%
% Nick Holschuh / Claude, 2026-12-17

%% User Setup
% =====================================================================
param_fn_name = 'rds_param_2019_Antarctica_TObas.xlsx';
day_seg_regexp = '^2019122[67]_';   % T09A segments are 20191226_*, T10A 20191227_*
cluster_type = 'slurm';             % 'debug' to step through interactively
redo_records = false;               % true: re-create records files that already exist

% GPS file for each date (relative to gRadar.support_path; made by Step 2)
gps_fns = { ...
  '^20191226_', 'gps/2019_Antarctica_TObas/gps_20191226_T09.mat'; ...
  '^20191227_', 'gps/2019_Antarctica_TObas/gps_20191227_T10.mat'; ...
  };

%% Toolbox version compatibility (ct_* functions were renamed opr_* in 2025)
% =====================================================================
if exist('opr_set_params','file')
  set_params = @opr_set_params;
  filename_param = @opr_filename_param;
  filename_support = @opr_filename_support;
else
  set_params = @ct_set_params;
  filename_param = @ct_filename_param;
  filename_support = @ct_filename_support;
end

%% Parameters
% =====================================================================
params = read_param_xls(filename_param(param_fn_name));

cmd_fields = {'cmd.records','cmd.frames','cmd.qlook','cmd.sar','cmd.array','cmd.generic'};
for cmd_idx = 1:length(cmd_fields)
  params = set_params(params,cmd_fields{cmd_idx},0);
end
params = set_params(params,'cmd.records',1,'day_seg',day_seg_regexp);
params = set_params(params,'cmd.qlook',1,'day_seg',day_seg_regexp);
params = set_params(params,'cmd.frms',[],'day_seg',day_seg_regexp);

for gps_idx = 1:size(gps_fns,1)
  params = set_params(params,'records.gps.fn',gps_fns{gps_idx,2},'day_seg',gps_fns{gps_idx,1});
end
params = set_params(params,'records.frames.mode',2);
params = set_params(params,'records.frames.length',10000);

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

%% Run
% =====================================================================
global gRadar;
for param_idx = 1:length(params)
  if ~params(param_idx).cmd.records && ~params(param_idx).cmd.qlook
    continue;
  end
  % Skip records_create where the records file exists, and make any missing
  % frames file from it (records.frames.mode only acts inside records_create)
  tmp_param = merge_structs(params(param_idx),param_override);
  records_fn = filename_support(tmp_param,'','records');
  frames_fn = filename_support(tmp_param,'','frames');
  if exist(records_fn,'file') && ~redo_records
    params(param_idx).cmd.records = 0;
    fprintf('%s: records exist, skipping records_create\n', params(param_idx).day_seg);
    if ~exist(frames_fn,'file')
      % Called outside master, so merge gRadar in as master does (frames_autogenerate
      % reads e.g. opr_file_lock from it)
      frames_autogenerate(params(param_idx),merge_structs(gRadar,param_override));
    end
  elseif params(param_idx).cmd.records
    fprintf('%s %s\n', params(param_idx).day_seg, params(param_idx).records.gps.fn);
  end
end
ctrl_chain = master(params,param_override);
cluster_print_chain(ctrl_chain);
[chain_fn,chain_id] = cluster_save_chain(ctrl_chain);
ctrl_chain = cluster_run(ctrl_chain);
