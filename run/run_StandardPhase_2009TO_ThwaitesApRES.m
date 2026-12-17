% run_StandardPhase_2009TO_ThwaitesApRES.m
%
% Phase-preserving SAR + array processing of the airborne radar lines that follow the GHOST
% ApRES flowline (Line 05) on Thwaites, so that englacial layer slopes can be measured with
% ndh.delay_doppler.
%
% Two groups, both 150 MHz deep sounders:
%   1. PRIMARY  2019_Antarctica_TObas rds (BAS PASIN-2, 143.5-156.5 MHz, ITGC 2019/20).
%      Flight T09 (2019-12-26, ~22:19-22:38 UTC) runs within ~190 m of the ApRES line for its
%      full length (0.5-71.6 km, including G2-38-05 at 28.6 km); T10 (2019-12-27, ~04:15-04:21
%      UTC) repeats 47.7-71.6 km within ~80 m. (From the BAS UK-PDC NetCDFs, whose processed
%      chirp data are real-valued, coherently stacked and ~24 m spaced.)
%      Segment numbers are not in the public opr_params, so frames are picked automatically:
%      every frame of a 20191226/20191227 segment with a record within near_dist of the line.
%   2. SECONDARY 2009_Antarctica_TO rds (MCoRDS, 140-160 MHz, 6 channels). 20100112_01 passes
%      ~9 deg oblique to the line, within 1 km of 45 sites from 35.5 to 67.6 km. Optional
%      cross-flow lines cross the line every ~1 km from 27.4 to 67.4 km (cross-flow slope only).
%
% Recipe follows the standard_phase_ndh setup in
%   74_Multipass/TeX_Writeup_Petermann/Code_for_Submission/DebrisTrains/
%     RadarProcessing_Scripts/run10_array_rds_ndh.m
% and the 2024_Antarctica_GroundGHOST CSARP_standard_phase_ndh product
% (sigma_x = 1, presums = 1, fk SAR; array.method = 'standardphase', no multilooking).
%
% Outputs (under gRadar.out_path/rds/<season>/):
%   CSARP_sar_phase_ndh/       fk SAR intermediate at sigma_x. New path, so any existing
%                              CSARP_sar (and its sar_coord) is untouched.
%   CSARP_standard_phase_ndh/  complex echograms at sigma_x trace spacing, no multilooking.
%                              ndh.radar_load returns Data as complex64.
%
% Why these settings: a layer dipping at theta (in ice) has along-track phase that cycles at
% k = 2*sin(theta)/lambda_ice, with lambda_ice = c/(fc*sqrt(3.15)) = 1.13 m at 150 MHz. To
% avoid aliasing, dx < lambda_ice/(4*sin(theta)). sigma_x = 1 m with dline = 1 is unaliased to
% ~16 deg (the posted 2009 standard product, 15 m traces, aliases above ~1.1 deg).
% line_rng = 0 / bin_rng = 0 keep the phase of each pixel.
%
% CHECK BEFORE RUNNING (PASIN): in 2019/20 PASIN ran in polarimetric mode, with the 4 antennas
% in each wing array at 90 deg to one another. If the 2019 sheet's array.imgs sums all four
% antennas of a wing, the coherent sum mixes polarizations. For delay-doppler a single
% co-polarized channel (or a co-polarized pair) is cleaner; see pasin_array_imgs below.
%
% Volume: ~20,000 traces x ~2000 samples x 8 bytes ~ 0.3 GB per 20 km of output per image.
% The CSARP_sar_phase_ndh intermediates are per channel and several times larger.
%
% After it runs: copy CSARP_standard_phase_ndh/<seg> into
%   /mnt/data01/Data/RadarData/Antarctica/<season>/CSARP_standard_phase_ndh/
% on the workstation, and pass center_freq=150e6 to ndh.delay_doppler.
%
% Nick Holschuh / Claude, 2026-12-17

%% User Setup
% =====================================================================
cluster_type = 'slurm';     % 'debug' to step through one frame interactively
sigma_x = 1;                % along-track output spacing (m)

run_pasin = 0;              % 2019_Antarctica_TObas PASIN, T09 + T10. OFF: use run_PASIN2019_Step1-4 instead (preprocess -> gps -> records/qlook -> sar/array)
run_2009_alongflow = 1;     % SECONDARY: 2009_Antarctica_TO along-flow passes
run_2009_crossflow = 0;     % optional: 2009_Antarctica_TO cross-flow lines

sar_path = 'sar_phase_ndh';
array_path = 'standard_phase_ndh';

%%%%%%%%%%%%%%%%%%% ApRES Line 05: G1-21-05 (downstream end) to ~70 km upstream [lat lon]
apres_line_ll = [-76.00219103 -107.571318; -76.62784796 -107.941881];
near_dist = 2000;           % m; frames with any record this close to the line are processed

%%%%%%%%%%%%%%%%%%% PASIN channel override (empty = keep the spreadsheet's array.imgs)
% e.g. {[1 1]} for waveform 1 (port 4 us chirp), adc 1 only. Look at the 2019 sheet's
% radar.wfs and array.imgs first to pick a co-polarized channel.
pasin_array_imgs = {};

%%%%%%%%%%%%%%%%%%% Jobs: {spreadsheet, day_seg regexp, frames ([] = auto by distance to line)}
jobs = cell(0,3);
if run_pasin
  jobs(end+1,:) = {'rds_param_2019_Antarctica_TObas.xlsx', '^2019122[67]_', []};
end
if run_2009_alongflow
  jobs(end+1,:) = {'rds_param_2009_Antarctica_TO.xlsx', '^20100112_01$', 1:12};
end
if run_2009_crossflow
  jobs(end+1,:) = {'rds_param_2009_Antarctica_TO.xlsx', '^20100104_01$', 4:8};
  jobs(end+1,:) = {'rds_param_2009_Antarctica_TO.xlsx', '^20100103_02$', [5:15 17]};
  jobs(end+1,:) = {'rds_param_2009_Antarctica_TO.xlsx', '^20100103_01$', 4:15};
  jobs(end+1,:) = {'rds_param_2009_Antarctica_TO.xlsx', '^20100101_02$', 4:18};
end

%%%%%%%%%%%%%%%%%%% Cluster (same limits as run09/run10_*_rds_ndh.m)
param_override = [];
param_override.cluster.type = cluster_type;
param_override.cluster.max_time_per_job = 172800;
param_override.cluster.cpu_time_mult = 10;
param_override.cluster.mem_mult = 10;
param_override.cluster.mem_mult_mode = 'auto';
param_override.cluster.max_cpu_time_mode = 'truncate';
param_override.cluster.max_mem_mode = 'truncate';
param_override.cluster.stop_on_error = 0;
% param_override.cluster.rerun_only = true;

%% Automated Section
% =====================================================================
% Local flat-earth frame centred on the ApRES line (error <1% over 70 km at 76 S), used only to
% decide which frames come near the line.
lat0 = mean(apres_line_ll(:,1));
lon0 = mean(apres_line_ll(:,2));
m_per_deg_lat = 111132.954 - 559.822*cosd(2*lat0);
m_per_deg_lon = 111412.84*cosd(lat0);
line_e = (apres_line_ll(:,2)-lon0)*m_per_deg_lon;
line_n = (apres_line_ll(:,1)-lat0)*m_per_deg_lat;
line_len = hypot(diff(line_e),diff(line_n));
line_dir = [diff(line_e) diff(line_n)]/line_len;

% ct_* functions were renamed opr_* in OPR in 2025; use whichever exists
if exist('opr_set_params','file')
  set_params = @opr_set_params;
  filename_param = @opr_filename_param;
else
  set_params = @ct_set_params;
  filename_param = @ct_filename_param;
end

ctrl_chain = {};
sheet_names = unique(jobs(:,1),'stable');
for sheet_idx = 1:length(sheet_names)
  params = read_param_xls(filename_param(sheet_names{sheet_idx}));

  %%%%%%%%%%%%%%%%% Enable only sar + array, only for this sheet's jobs
  cmd_fields = {'cmd.records','cmd.frames','cmd.qlook','cmd.sar','cmd.array','cmd.generic'};
  for cmd_idx = 1:length(cmd_fields)
    params = set_params(params,cmd_fields{cmd_idx},0);
  end

  sheet_jobs = jobs(strcmp(jobs(:,1),sheet_names{sheet_idx}),:);
  for param_idx = 1:length(params)
    for job_idx = 1:size(sheet_jobs,1)
      if isempty(regexp(params(param_idx).day_seg,sheet_jobs{job_idx,2},'once'))
        continue;
      end
      if isfield(params(param_idx).cmd,'notes') && ischar(params(param_idx).cmd.notes) ...
          && ~isempty(regexpi(params(param_idx).cmd.notes,'do not process','once'))
        fprintf('%s: skipped, notes say do not process\n', params(param_idx).day_seg);
        continue;
      end
      frms = sheet_jobs{job_idx,3};
      if isempty(frms)
        %%%%%%%%%%%%% Frames whose records come within near_dist of the ApRES line
        records = records_load(params(param_idx),'lat','lon');
        frames = frames_load(params(param_idx));
        rec_e = (records.lon-lon0)*m_per_deg_lon;
        rec_n = (records.lat-lat0)*m_per_deg_lat;
        u = (rec_e-line_e(1))*line_dir(1) + (rec_n-line_n(1))*line_dir(2);
        v = -(rec_e-line_e(1))*line_dir(2) + (rec_n-line_n(1))*line_dir(1);
        near_recs = find(abs(v) < near_dist & u > -near_dist & u < line_len+near_dist);
        if isempty(near_recs)
          continue;
        end
        frame_edges = [frames.frame_idxs(:).' length(records.lat)+1];
        frms = unique(discretize(near_recs,frame_edges));
        frms = frms(~isnan(frms));
        fprintf('%s: %d records within %d m of the ApRES line, u = %.1f to %.1f km\n', ...
          params(param_idx).day_seg, length(near_recs), near_dist, min(u(near_recs))/1e3, max(u(near_recs))/1e3);
      end
      params(param_idx).cmd.sar = 1;
      params(param_idx).cmd.array = 1;
      params(param_idx).cmd.frms = frms;
      fprintf('%s %s: frames %s\n', params(param_idx).season_name, params(param_idx).day_seg, mat2str(frms));
    end
  end

  %%%%%%%%%%%%%%%%% SAR: fk, fine along-track sampling, separate output path
  % imgs, mocomp, start_eps and chunk_len stay as in the spreadsheet.
  params = set_params(params,'sar.out_path',sar_path);
  params = set_params(params,'sar.coord_path',sar_path);
  params = set_params(params,'sar.sigma_x',sigma_x);
  params = set_params(params,'sar.sub_aperture_steering',0);

  %%%%%%%%%%%%%%%%% Array: coherent channel sum that keeps phase, no multilook, no decimation
  params = set_params(params,'array.in_path',sar_path);
  params = set_params(params,'array.out_path',array_path);
  params = set_params(params,'array.method','standardphase');
  params = set_params(params,'array.tomo_en',0);
  params = set_params(params,'array.bin_rng',0);
  params = set_params(params,'array.line_rng',0);
  params = set_params(params,'array.dbin',1);
  params = set_params(params,'array.dline',1);
  params = set_params(params,'array.ft_over_sample',1);
  if ~isempty(pasin_array_imgs) && ~isempty(strfind(sheet_names{sheet_idx},'TObas'))
    params = set_params(params,'array.imgs',pasin_array_imgs);
  end

  %%%%%%%%%%%%%%%%% One chain per segment: sar, then array on that segment's sar output
  % master merges gRadar into param_override itself.
  ctrl_chain = cat(2,ctrl_chain,master(params,param_override));
end

cluster_print_chain(ctrl_chain);
[chain_fn,chain_id] = cluster_save_chain(ctrl_chain);

% To run now rather than later from the saved chain:
% ctrl_chain = cluster_run(ctrl_chain);
