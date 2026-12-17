function gps_files = pasin_make_gps(nav_dir,season_name,redo)
% gps_files = pasin_make_gps(nav_dir,season_name,redo)
%
% opr_ndh addition. Makes an OPR gps file from every BAS TerraPOS navigation
% text file (*.txt) directly in nav_dir, and lists what each covers, so that
% segments can be matched to the file that spans them (a BAS file can cover
% more than one flight: T09.txt also covers T10). Runs gps_create inside this
% function so its workspace variables (params, file_idx, ...) cannot clobber
% the caller's.
%
% nav_dir: e.g. .../PASIN/2019_Antarctica_TObas/GPS_IMU/Terapos_Grav_final
% season_name: e.g. '2019_Antarctica_TObas'
% redo: true to remake gps files that already exist (default false)
%
% Output files: gRadar.support_path/gps/<season_name>/gps_bas_<name>.mat
%   (e.g. gps_bas_T09.mat, gps_bas_T09_GNSS.mat)
% Format (as gps_create_2019_Antarctica_TObas.m reads the season's BAS files):
%   whitespace ASCII, date (M/D/Y) time lat lon elev roll pitch heading + 7
%   columns, GPS time. The header length is found from the first line that
%   starts with a date and time. Files with 'GNSS' in the name are GNSS-only
%   solutions at the forward antenna ('bas_gnss-final20200306'); the others
%   are IMU solutions at the gravimeter ('bas-final20200306'); lever_arm.m
%   uses that prefix. Positions are converted from GRS80 to WGS84 (~0.1 mm,
%   as the upstream script does).
%
% gps_files: struct array, one per navigation file:
%   .name      e.g. 'T09' or 'T09_GNSS'
%   .fn        gps file relative to gRadar.support_path, as records.gps.fn takes it
%   .is_gnss   true for GNSS-only solutions
%   .start     first gps_time converted to UTC (seconds since 1970)
%   .stop      last gps_time converted to UTC
%   .max_gap   longest gap between fixes (s)
%   .utc       fix times (UTC, s since 1970), to check coverage of a segment
%
% Nick Holschuh / Claude, 2026-12-17

if ~exist('redo','var') || isempty(redo)
  redo = false;
end
global gRadar;
gps_path = fullfile(gRadar.support_path,'gps',season_name);
if ~exist(gps_path,'dir')
  mkdir(gps_path);
end

nav_fns = dir(fullfile(nav_dir,'*.txt'));
nav_fns = sort({nav_fns.name});
if isempty(nav_fns)
  error('No *.txt navigation files in %s.', nav_dir);
end

%% gps_create inputs for files that need making
% =====================================================================
file_idx = 0; in_fns = {}; out_fns = {}; date_str = {}; file_type = {}; params = {}; gps_source = {};
sync_flag = {}; sync_fns = {}; sync_file_type = {}; sync_params = {};
names = cell(size(nav_fns));
for nav_idx = 1:length(nav_fns)
  [~,names{nav_idx}] = fileparts(nav_fns{nav_idx});
  out_fn = sprintf('gps_bas_%s.mat',names{nav_idx});
  if exist(fullfile(gps_path,out_fn),'file') && ~redo
    continue;
  end
  in_fn = fullfile(nav_dir,nav_fns{nav_idx});
  % Header length: lines before the first "M/D/Y H:M:S" line
  fid = fopen(in_fn);
  headerlines = [];
  for line_idx = 0:200
    tline = fgetl(fid);
    if ~ischar(tline)
      break;
    end
    if ~isempty(regexp(tline,'^\s*\d{1,2}/\d{1,2}/\d{4}\s+\d{1,2}:\d{2}:\d{2}','once'))
      headerlines = line_idx;
      break;
    end
  end
  fclose(fid);
  if isempty(headerlines)
    % Fall back on the upstream counts (34 IMU, 33 GNSS-only)
    if ~isempty(regexpi(nav_fns{nav_idx},'gnss','once'))
      headerlines = 33;
    else
      headerlines = 34;
    end
    warning('%s: no "M/D/Y H:M:S" line found in the first 200 lines; assuming %d header lines.', in_fn, headerlines);
  end

  file_idx = file_idx + 1;
  in_fns{file_idx} = {in_fn};
  out_fns{file_idx} = out_fn;
  date_str{file_idx} = names{nav_idx};
  file_type{file_idx} = 'General_ASCII';
  params{file_idx} = struct('time_reference','gps');
  params{file_idx}.format_str = '%s%s%f%f%f%f%f%f%f%f%f%f%f%f%f';
  params{file_idx}.types = {'date_MDY','time_HMS','lat_deg','lon_deg',...
    'elev_m','roll_deg','pitch_deg','heading_deg','f1','f2','f3','f4',...
    'f5','f6','f7'};
  params{file_idx}.textscan = {};
  params{file_idx}.headerlines = headerlines;
  if ~isempty(regexpi(names{nav_idx},'gnss','once'))
    gps_source{file_idx} = 'bas_gnss-final20200306';
  else
    gps_source{file_idx} = 'bas-final20200306';
  end
  % PASIN record times come from the file-name UTC time stamps, so no sync
  sync_flag{file_idx} = 0;
  fprintf('%s: %d header lines, %s\n', in_fn, headerlines, gps_source{file_idx});
end

%% gps_create and GRS80 -> WGS84
% =====================================================================
if file_idx > 0
  new_out_fns = out_fns;
  gps_create;
  physical_constants;
  for out_idx = 1:length(new_out_fns)
    out_fn = fullfile(gps_path,new_out_fns{out_idx});
    gps = load(out_fn);
    [x,y,z] = geodetic2ecef(gps.lat/180*pi, gps.lon/180*pi, gps.elev, GRS80.ellipsoid);
    [gps.lat,gps.lon,gps.elev] = ecef2geodetic(x, y, z, WGS84.ellipsoid);
    gps.lat = gps.lat*180/pi;
    gps.lon = gps.lon*180/pi;
    save(out_fn,'-append','-struct','gps','lat','lon','elev');
  end
end

%% What each gps file covers
% =====================================================================
gps_files = struct('name',{},'fn',{},'is_gnss',{},'start',{},'stop',{},'max_gap',{},'utc',{});
for nav_idx = 1:length(names)
  out_fn = fullfile(gps_path,sprintf('gps_bas_%s.mat',names{nav_idx}));
  if ~exist(out_fn,'file')
    continue;
  end
  gps = load(out_fn,'gps_time');
  utc = gps.gps_time - utc_leap_seconds(gps.gps_time(1));
  gps_file = [];
  gps_file.name = names{nav_idx};
  gps_file.fn = fullfile('gps',season_name,sprintf('gps_bas_%s.mat',names{nav_idx}));
  gps_file.is_gnss = ~isempty(regexpi(names{nav_idx},'gnss','once'));
  gps_file.start = utc(1);
  gps_file.stop = utc(end);
  gps_file.max_gap = max([0 diff(utc)]);
  gps_file.utc = utc;
  gps_files(end+1) = gps_file;
  fprintf('%-12s %s to %s UTC, longest gap %.0f s\n', gps_file.name, ...
    datestr(epoch_to_datenum(gps_file.start)), datestr(epoch_to_datenum(gps_file.stop)), gps_file.max_gap);
end
