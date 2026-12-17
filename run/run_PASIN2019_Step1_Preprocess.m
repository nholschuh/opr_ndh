% run_PASIN2019_Step1_Preprocess.m
%
% Step 1 of 4 for OPR processing of BAS PASIN-2 flights T09A and T10A (ITGC,
% 2019-12-26/27), which fly along the GHOST ApRES flowline on Thwaites.
%
%   run_PASIN2019_Step1_Preprocess.m    inspect raw data, then preprocess -> segments,
%                                       and write the segment rows into
%                                       opr_params_ndh/rds_param_2019_Antarctica_TObas.xlsx
%   run_PASIN2019_Step2_GPS.m           BAS TerraPOS text -> OPR gps files
%   run_PASIN2019_Step3_RecordsQlook.m  records, frames, qlook (surface)
%   run_PASIN2019_Step4_SarArray.m      fk SAR (sigma_x = 1 m) + standardphase array,
%                                       only the frames near the ApRES line
%
% Needs opr at origin/main (opr_* names) and these opr_ndh files on the path:
%   missions/default_radar_params_2019_Antarctica_TObas_rds.m  (new)
%   processing/lever_arm.m          (override: adds 2019_Antarctica_TObas rds)
%   opr_support/preprocess_task_bas.m (override: reads 'pri' from the data
%                                     file when there is no X_pri.mat)
%   utility/opr_filename_param.m    (override: finds the sheet in param_path_ndh)
% Check with: which -all lever_arm
%
% Nick Holschuh / Claude, 2026-12-17

%% User Setup
% =====================================================================
base_dir = '/kucresis/scratch/data/PASIN/2019_Antarctica_TObas';

% {base_dir, config_folder_name, board_folder_name, date_str}
% %b becomes 'Port' or 'Star' (see records.file.boards in the defaults file).
% T09A: 2019-12-26 22:15-23:45 UTC; on the ApRES line 22:19-22:38.
% T10A: 2019-12-27 00:55-04:21 UTC; on the ApRES line 04:15-04:21.
preprocess_list = { ...
  '','','T09A_%b','20191226'; ...
  '','','T10A_%b','20191227'; ...
  };

run_inspection = 1;   % section below: check the raw files match what the defaults assume
run_preprocess = 1;
run_write_params = 1; % write preprocess's segment rows into the parameter spreadsheet

%% Inspection: check the raw files against the 2016 assumptions
% =====================================================================
% preprocess_task_bas.m reads 'pri' (the radar pulse counter) from X_pri.mat,
% or, with the opr_ndh override, from X.mat itself when there is no _pri file,
% and 's' (samples x records) from X.mat. The whos listing below should show
% 's', and 'pri' if no _pri files are counted.
if run_inspection
  readme_fn = fullfile(base_dir,'ITGC2019_readme.txt');
  if exist(readme_fn,'file')
    fprintf('==== %s\n', readme_fn);
    type(readme_fn);
  end
  % Step 2 assumes Terapos_Grav_final holds per-flight ASCII files in the BAS
  % format of the season's accum gps inputs (34 header lines). Print what is
  % there for T09/T10 and the first 40 lines of each, to check.
  gps_dir = fullfile(base_dir,'GPS_IMU','Terapos_Grav_final');
  gps_fns = get_filenames(gps_dir,'','','',struct('recursive',true));
  fprintf('==== %s: %d files\n', gps_dir, length(gps_fns));
  fprintf('  %s\n', gps_fns{:});
  for flight = {'T09','T10'}
    flight_fns = gps_fns(~cellfun(@isempty,regexp(gps_fns,['[/\\]' flight{1} '[^/\\]*$'])));
    for fn_idx = 1:length(flight_fns)
      fprintf('==== head of %s\n', flight_fns{fn_idx});
      fid = fopen(flight_fns{fn_idx});
      for line_idx = 1:40
        tline = fgetl(fid);
        if ~ischar(tline); break; end
        fprintf('%s\n', tline);
      end
      fclose(fid);
    end
  end

  for list_idx = 1:size(preprocess_list,1)
    for board = {'Port','Star'}
      board_dir = fullfile(base_dir,strrep(preprocess_list{list_idx,3},'%b',board{1}));
      fns = dir(fullfile(board_dir,'*.mat'));
      fns = {fns.name};
      pri_mask = ~cellfun(@isempty,regexp(fns,'_pri\.mat$'));
      data_fns = fns(~pri_mask);
      fprintf('==== %s: %d data files, %d _pri files\n', board_dir, length(data_fns), sum(pri_mask));
      if isempty(data_fns)
        continue;
      end
      fprintf('  first: %s\n  last:  %s\n', data_fns{1}, data_fns{end});

      % Filename parse (shared OPR function) and file contents
      example_fn = fullfile(board_dir,data_fns{1});
      fname = fname_info_bas(example_fn);
      fprintf('  fname_info_bas: name=%s  start=%s UTC  file_idx=%d  adc=%d\n', ...
        fname.name, datestr(fname.datenum,'yyyy-mm-dd HH:MM:SS'), fname.file_idx, fname.wfs.adc);
      whos('-file',example_fn)

      % Count files per tx-rx-waveform combination (expect equal counts)
      combos = regexp(data_fns,'_(Tx\w+_Rx\w+_[CJ]\d+L\d)_','tokens','once');
      combos = cellfun(@(c) c{1},combos,'UniformOutput',false);
      [u_combos,~,combo_idx] = unique(combos);
      for combo = 1:length(u_combos)
        fprintf('  %-26s %d\n', u_combos{combo}, sum(combo_idx==combo));
      end
    end
  end
end

%% Preprocess
% =====================================================================
% Writes headers to the OPR tmp folder, splits each flight into segments at
% time gaps > 10 s, and prints the cmd/records/qlook/sar/array/radar/post rows
% for each segment, also saved to opr_tmp/param/rds/<season>/YYYYMMDD.txt.
% The columns come from rds_param_2019_Antarctica_TObas.xlsx in
% opr_params_ndh (found through the opr_ndh opr_filename_param override); if
% preprocess cannot find that sheet it warns "Sheet cmd not found" and prints
% no rows. Headers from an earlier run are reused (reuse_tmp_files), so a
% rerun to get the rows is quick.
if run_preprocess
  param = [];
  param.preprocess = [];
  param.preprocess.default = {};
  for list_idx = 1:size(preprocess_list,1)
    param.preprocess.default{list_idx} = @default_radar_params_2019_Antarctica_TObas_rds;
    param.preprocess.file{list_idx}.base_dir = fullfile(base_dir,preprocess_list{list_idx,1});
    param.preprocess.file{list_idx}.config_folder_name = preprocess_list{list_idx,2};
    param.preprocess.file{list_idx}.board_folder_name = preprocess_list{list_idx,3};
    param.preprocess.date_str{list_idx} = preprocess_list{list_idx,4};
  end

  param_override = [];
  param_override.season_name = '2019_Antarctica_TObas';
  param_override.preprocess.reuse_tmp_files = true;
  param_override.cluster.type = 'debug';

  global gRadar;
  param_override = merge_structs(gRadar,param_override);

  % Resolve the parameter spreadsheet here and stop before the header pass if
  % preprocess could not print rows from it: preprocess reads the sheet only
  % at the end, through read_param_xls_print_headers (opr_ndh override, which
  % reads .xlsx as read_param_xls does), and prints no rows when that fails.
  % The path found here is handed to preprocess explicitly.
  if isfield(gRadar,'param_path_ndh')
    fprintf('gRadar.param_path_ndh: %s\n', strjoin(cellstr(gRadar.param_path_ndh),', '));
  else
    fprintf('gRadar.param_path_ndh is not set; only gRadar.param_path (%s) is searched\n', gRadar.param_path);
  end
  param_fn = opr_filename_param(param_override,'rds_param_2019_Antarctica_TObas.xlsx');
  fprintf('Parameter spreadsheet: %s\n', param_fn);
  if ~exist(param_fn,'file')
    error(['%s does not exist. Pull opr_params_ndh into the folder gRadar.param_path_ndh names', ...
      ' (or set gRadar.param_path_ndh to the clone), then rerun.'], param_fn);
  end
  fprintf('  %s\n', which('read_param_xls_print_headers'));
  if isempty(read_param_xls_print_headers(param_fn,'cmd'))
    error(['read_param_xls_print_headers reads no cmd columns from %s, so preprocess would print', ...
      ' no rows. Check that the opr_ndh override above is the one in use.'], param_fn);
  end
  param_override.preprocess.param_fn = param_fn;

  ctrl_chain = preprocess(param,param_override);
  cluster_print_chain(ctrl_chain);
  ctrl_chain = cluster_run(ctrl_chain);
end

%% Write the segment rows into the parameter spreadsheet
% =====================================================================
% param_txt_to_xls (opr_ndh/utility) adds the rows from each day's text file
% to the sheet, replacing rows of the same segment and keeping every sheet
% sorted by segment, then reads the sheet back with read_param_xls. Review
% the rows (cmd.notes, frames) and commit the sheet in opr_params_ndh.
if run_write_params
  param = struct('radar_name','rds','season_name','2019_Antarctica_TObas');
  txt_fns = cellfun(@(d) opr_filename_opr_tmp(param,'','param',[d '.txt']), ...
    preprocess_list(:,4),'UniformOutput',false);
  xls_fn = opr_filename_param(param,'rds_param_2019_Antarctica_TObas.xlsx');
  param_txt_to_xls(txt_fns,xls_fn);
end
