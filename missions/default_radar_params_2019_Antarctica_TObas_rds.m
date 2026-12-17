function [param,defaults] = default_radar_params_2019_Antarctica_TObas_rds(adcs,board_names)
% [param,defaults] = default_radar_params_2019_Antarctica_TObas_rds(adcs,board_names)
%
% adcs: optional vector of receivers to map (1-4 port, 5-8 belly, 9-12
%   starboard); each gets all five waveforms. Default [1:4 9:12] (no belly).
%   run_PASIN2019_Overnight_StandardMusic passes the receivers recorded on
%   every flight of a day, so days with a working belly array (T04, T05) map it.
% board_names: optional 1x3 cell, the board names of the port, belly and
%   starboard receivers. preprocess puts them in place of %b in
%   board_folder_name, and the match is case-sensitive, so they must match the
%   folders on disk. Default {'Port','Belly','Star'}. The overnight script
%   passes the raw folder names (e.g. {'T11A_port','','T11A_Star'}, with
%   board_folder_name '%b') for one-flight days.
%
% RDS: 2019_Antarctica_TObas (BAS PASIN-2, ITGC 2019/20, Twin Otter VP-FBL)
%
% Adapted from default_radar_params_2016_Antarctica_TObas_rds.m (Paden; Arenas
% Pingarron updates on origin/apingarron_sta). Same digital system, file format
% (records.file.version 414, one .mat file per tx-rx-waveform per 20 s) and
% waveform sequence:
%
%   wf 1: 1 us chirp, port array (P1234) transmits
%   wf 2: 4 us chirp, port, 0 deg       } zero-pi pair, summed with
%   wf 3: 4 us chirp, port, 180 deg     } weights +0.5/-0.5 (wf 2 .next = 3)
%   wf 4: 4 us chirp, starboard (S9ABC), 0 deg     } zero-pi pair
%   wf 5: 4 us chirp, starboard, 180 deg           }
%
%   adc 1-4  port elements P1..P4 (tip to hull)      H-pol (along-track, OPR convention)
%   adc 5-8  belly elements B5..B8 (DEAD from T09 on; mapped only when asked)
%   adc 9-12 starboard elements S9..SC (hull to tip) V-pol (along-wing, OPR convention)
%   (BAS/UK PDC metadata use the opposite H/V naming.)
%
% Differences from 2016:
%   - Belly array omitted from the file map by default (failed from flight
%     T09 onward); pass adcs including 5:8 for days it recorded.
%   - Images: qlook uses port tx / port rx (co-pol, wf 1 + wf 2); sar/array
%     produce two co-pol images, port-port (wf 2, adc 1:4) and starboard-
%     starboard (wf 4, adc 9:12), kept separate (array.img_comb empty).
%   - frames.mode = 0 (no frames from records_create); frames are made
%     separately (frames_autogenerate or frames_straight_lines).
%
% Nick Holschuh / Claude, 2026-12-17

%% Preprocess parameters
param.season_name = '2019_Antarctica_TObas';
param.radar_name = 'rds';

param.preprocess.digital_system_type = 'bas';
param.preprocess.header_load_func = @load;

param.preprocess.max_time_gap = 10;
param.preprocess.min_seg_size = 1;

%% Command worksheet
param.cmd.records = 1;
param.cmd.qlook = 1;
param.cmd.generic = 1;

%% Records worksheet
param.records.file.version = 414;
param.records.file.regexp = {};
param.records.data_map = {};
param.records.file.boards = {};
adc_names = {'RxP1','RxP2','RxP3','RxP4','RxB5','RxB6','RxB7','RxB8','RxS9','RxSA','RxSB','RxSC'};
if ~exist('adcs','var') || isempty(adcs)
  adcs = [1:4 9:12];
end
adcs = sort(adcs(:)).';
if adcs(1) ~= 1
  error('adc 1 (port P1) must be mapped: board 1 (adc 1, wf 1) defines the segments.');
end
if ~exist('board_names','var') || isempty(board_names)
  board_names = {'Port','Belly','Star'};
end
for adc = adcs
  adc_name = adc_names{adc};
  wf_names = {'TxP1234_%s_C13L1','TxP1234_%s_C13L4','TxP1234_%s_J13L4','TxS9ABC_%s_C13L4','TxS9ABC_%s_J13L4'};
  for wf = 1:length(wf_names)
    wf_name = wf_names{wf};
    param.records.file.regexp{end+1} = sprintf(['.*' wf_name '.*[0-9].mat'], adc_name);
    param.records.data_map{end+1} = [NaN NaN wf adc];
    param.records.file.boards{end+1} = board_names{ceil(adc/4)}; % 1-4 port, 5-8 belly, 9-12 star
  end
end
param.records.frames.geotiff_fn = 'antarctica/Landsat-7/Antarctica_LIMA_480m.tif';
param.records.frames.mode = 0;
param.records.frames.length = 10000;
param.records.gps.time_offset = 0;

%% Qlook worksheet
param.qlook.out_path = '';
param.qlook.block_size = 10000;
param.qlook.motion_comp = 0;
param.qlook.dec = 20;
param.qlook.inc_dec = 10;
param.qlook.surf.en = 1;
param.qlook.surf.profile = 'RDS_OIB';
param.qlook.img_comb = [4e-06 -inf 1e-06];
param.qlook.imgs = {[1*ones(4,1),(1:4).'],[2*ones(4,1),(1:4).']};

%% SAR worksheet
param.sar.out_path = '';
param.sar.chunk_len = 5000;
param.sar.combine_rx = 0;
param.sar.time_of_full_support = inf;
param.sar.mocomp.en = 1;
param.sar.mocomp.type = 2;
param.sar.mocomp.filter = {@butter  [2]  [0.1000]};
param.sar.mocomp.uniform_en = 1;
param.sar.sar_type = 'fk';
param.sar.sigma_x = 2.5;
param.sar.sub_aperture_steering = 0;
param.sar.st_wind = @hanning;
param.sar.start_eps = 3.15;
param.sar.imgs = {[2*ones(4,1),(1:4).'],[4*ones(4,1),(9:12).']};

%% Array worksheet
param.array.in_path = '';
param.array.array_path = '';
param.array.out_path = '';
param.array.method = 'standard';
param.array.window = @hanning;
param.array.bin_rng = 0;
param.array.line_rng = -5:5;
param.array.dbin = 1;
param.array.dline = 6;
param.array.DCM = [];
param.array.Nsv = 1;
param.array.theta_rng = [0 0];
param.array.sv_fh = @array_proc_sv;
param.array.diag_load = 0;
param.array.Nsig = 2;
param.array.imgs = param.sar.imgs;
param.array.img_comb = [];

%% Radar worksheet
param.radar.fs = 120e6;
param.radar.Tadc = []; % normally leave empty to use value in file header
param.radar.adc_bits = 14;
param.radar.Vpp_scale = 2;
param.radar.prf = 15625;
param.radar.lever_arm_fh = @lever_arm;
param.radar.Tadc_adjust = 0; % Calibrate later from the surface over known terrain
for wf = 1:5
  param.radar.wfs(wf).tukey = 0.1;
  param.radar.wfs(wf).f0 = 143.5e6;
  param.radar.wfs(wf).f1 = 156.5e6;
  param.radar.wfs(wf).rx_paths = [1:12]; % ADC to rx path mapping
  param.radar.wfs(wf).presums = 25;
  param.radar.wfs(wf).Tadc_adjust = 0;
end
param.radar.wfs(2).next = [3*ones(12,1) (1:12).'];
param.radar.wfs(4).next = [5*ones(12,1) (1:12).'];
param.radar.wfs(2).weight = 0.5*ones(1,12);
param.radar.wfs(3).weight = -0.5*ones(1,12);
param.radar.wfs(4).weight = 0.5*ones(1,12);
param.radar.wfs(5).weight = -0.5*ones(1,12);
param.radar.wfs(1).Tpd = 1e-6;
param.radar.wfs(2).Tpd = 4e-6;
param.radar.wfs(3).Tpd = 4e-6;
param.radar.wfs(4).Tpd = 4e-6;
param.radar.wfs(5).Tpd = 4e-6;
param.radar.wfs(1).adc_gains_dB = 27*ones(1,12); % Gain from the first LNA to the ADC
param.radar.wfs(2).adc_gains_dB = 45*ones(1,12);
param.radar.wfs(3).adc_gains_dB = 45*ones(1,12);
param.radar.wfs(4).adc_gains_dB = 45*ones(1,12);
param.radar.wfs(5).adc_gains_dB = 45*ones(1,12);
param.radar.wfs(1).tx_weights = [2000 2000 2000 2000 0 0 0 0 0 0 0 0];
param.radar.wfs(2).tx_weights = [2000 2000 2000 2000 0 0 0 0 0 0 0 0];
param.radar.wfs(3).tx_weights = [2000 2000 2000 2000 0 0 0 0 0 0 0 0];
param.radar.wfs(4).tx_weights = [0 0 0 0 0 0 0 0 2000 2000 2000 2000];
param.radar.wfs(5).tx_weights = [0 0 0 0 0 0 0 0 2000 2000 2000 2000];

Tsys = zeros(1,12)/1e9;
chan_equal_dB = zeros(1,12);
chan_equal_deg = zeros(1,12);
for wf = 1:5
  param.radar.wfs(wf).Tsys = Tsys;
  param.radar.wfs(wf).chan_equal_dB = chan_equal_dB;
  param.radar.wfs(wf).chan_equal_deg = chan_equal_deg;
end

%% Post worksheet
param.post.data_dirs = {'qlook'};
param.post.layer_dir = 'layerData';
param.post.maps_en = 1;
param.post.echo_en = 1;
param.post.layers_en = 0;
param.post.data_en = 0;
param.post.csv_en = 1;
param.post.concat_en = 1;
param.post.pdf_en = 1;
param.post.map.location = 'Antarctica';
param.post.map.type = 'combined';
param.post.echo.elev_comp = 2;
param.post.echo.depth = '[min(Surface_Depth)-100 max(Surface_Depth)+3000]';
param.post.echo.er_ice = 3.15;
param.post.ops.location = 'antarctic';

param.preprocess.param_worksheets = {};
%% analysis_noise worksheet
param.preprocess.param_worksheets{end+1} = 'analysis_noise';
param.analysis_noise.block_size = 10000;
param.analysis_noise.imgs = param.sar.imgs;
param.analysis_noise.cmd{1}.method = 'coh_noise';

%% analysis_equal worksheet
param.preprocess.param_worksheets{end+1} = 'analysis_equal';
param.analysis_equal.block_size = 10000;
param.analysis_equal.imgs = param.sar.imgs;
param.analysis_equal.cmd{1}.method = 'waveform';
param.analysis_equal.cmd{1}.start_time = struct('eval',struct('cmd','s=s-1.5e-6;'));
param.analysis_equal.cmd{1}.Nt = 128;
param.analysis_equal.cmd{1}.dec = 10;

%% analysis_spec worksheet
param.preprocess.param_worksheets{end+1} = 'analysis_spec';
param.analysis_spec.block_size = 10000;
param.analysis_spec.imgs = param.sar.imgs;
param.analysis_spec.cmd{1}.method = 'specular';
param.analysis_spec.cmd{1}.rlines = 128;
param.analysis_spec.cmd{1}.threshold = 40;
param.analysis_spec.cmd{1}.signal_doppler_bins = [1:4 125:128];
param.analysis_spec.cmd{1}.noise_doppler_bins = [12:117];

%% Radar Settings
defaults = {};

% Survey Mode (polarimetric: port H-pol, starboard V-pol, OPR convention)
default.name = 'Survey Mode 143.5-156.5 MHz polarimetric';
defaults{end+1} = default;
