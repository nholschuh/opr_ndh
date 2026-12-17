% run_PASIN2019_Step2_GPS.m
%
% Makes OPR gps files for PASIN flights T09A and T10A from the BAS GNSS/IMU
% solutions in .../PASIN/2019_Antarctica_TObas/GPS_IMU/Terapos_Grav_final
% (TerraPOS PPP + IMU solution referenced to the IMAR gravimeter, the same BAS
% product the accum3 gps files for this season were made from). GPS_IMU also
% holds 'bot' and 'picks', which look like BAS bed/surface picks, not navigation.
%
% Outputs go to gRadar.support_path/gps/2019_Antarctica_TObas/ as
%   gps_20191226_T09.mat, gps_20191227_T10.mat
% and NOT as the usual gps_YYYYMMDD.mat: gps_20191226.mat already exists there,
% made from BAS flight T07 (02:15-03:48 UTC, the accum3 segment 20191226_01), and
% T09 flew the same UTC day. run_PASIN2019_Step3_RecordsQlook.m points records at these files through
% param.records.gps.fn, so the accum products are left alone.
%
% FORMAT ASSUMPTION: the BAS T09/T10 files have the same layout as the
% T01-T22 files that gps_create_2019_Antarctica_TObas.m reads for the accum
% radar (same aircraft, same season, same BAS processing): whitespace ASCII,
% date time lat lon elev roll pitch heading + 7 more columns, 34 header lines
% for IMU-processed flights (positions at the IMAR gravimeter, lever-arm source
% 'bas') or 33 for GNSS-only flights (positions at the forward GPS antenna,
% source 'bas_gnss'). run_PASIN2019_Step1_Preprocess.m prints the T09/T10 files; open the T09/T10 files and check
% the header count and which reference point they state before running this.
%
% Nick Holschuh / Claude, 2026-12-17

%% User Setup
% =====================================================================
in_base_path = '/kucresis/scratch/data/PASIN/2019_Antarctica_TObas/GPS_IMU/Terapos_Grav_final';

% {flight, date for output name, input file relative to in_base_path (empty =
%  search in_base_path and its subfolders for files starting with the flight
%  name and print them; the first is used), headerlines, gps_source}
% gps_source must start with 'bas-' (IMU solution at the gravimeter) or
% 'bas_gnss-' (GNSS-only, at the forward antenna): lever_arm.m picks the
% reference point from that prefix.
% Terapos_Grav_final holds T09.txt and T09_GNSS.txt (plus 1 Hz .ASC copies in
% 1Hz/), the same IMU/GNSS split the upstream accum script uses for T06. The
% IMU file is used; the printed time span below must cover T09's pass along the
% ApRES line (22:19-22:38 UTC), otherwise use T09_GNSS.txt with 33 header lines
% and 'bas_gnss-final20200306'. There is no T10 file in Terapos_Grav_final, but
% T09.txt runs from 26-Dec-2019 22:12:09 to 27-Dec-2019 04:57:03 UTC, which
% spans the T10A radar data (00:55-04:21) as well as T09A (22:15-23:45), so T10
% is made from the same file. The gap check at the end must show no hole over
% either radar window. An empty file name searches for '<flight>*' and skips
% the flight if nothing is found.
flight_list = { ...
  'T09','20191226','T09.txt',34,'bas-final20200306'; ...
  'T10','20191227','T09.txt',34,'bas-final20200306'; ...
  };

%% Setup for gps_create
% =====================================================================
global gRadar;
season_name = '2019_Antarctica_TObas';
gps_path = fullfile(gRadar.support_path,'gps',season_name);
if ~exist(gps_path,'dir')
  mkdir(gps_path);
end

file_idx = 0; in_fns = {}; out_fns = {}; date_str = {}; file_type = {}; params = {}; gps_source = {};
sync_flag = {}; sync_fns = {}; sync_file_type = {}; sync_params = {};

for flight_idx = 1:size(flight_list,1)
  flight = flight_list{flight_idx,1};
  in_fn = flight_list{flight_idx,3};
  if isempty(in_fn)
    in_fn = get_filenames(in_base_path,flight,'','',struct('recursive',true));
    if isempty(in_fn)
      warning('No %s* file under %s: skipping %s. Set its filename in flight_list once found.', ...
        flight, in_base_path, flight);
      continue;
    end
    fprintf('%s candidates:\n', flight); fprintf('  %s\n', in_fn{:});
    in_fn = in_fn{1};
  else
    in_fn = fullfile(in_base_path,in_fn);
  end
  fprintf('%s: %s\n', flight, in_fn);

  file_idx = file_idx + 1;
  in_fns{file_idx} = {in_fn};
  out_fns{file_idx} = sprintf('gps_%s_%s.mat', flight_list{flight_idx,2}, flight);
  date_str{file_idx} = flight_list{flight_idx,2};
  file_type{file_idx} = 'General_ASCII';
  params{file_idx} = struct('time_reference','gps');
  params{file_idx}.format_str = '%s%s%f%f%f%f%f%f%f%f%f%f%f%f%f';
  params{file_idx}.types = {'date_MDY','time_HMS','lat_deg','lon_deg',...
    'elev_m','roll_deg','pitch_deg','heading_deg','f1','f2','f3','f4',...
    'f5','f6','f7'};
  params{file_idx}.textscan = {};
  params{file_idx}.headerlines = flight_list{flight_idx,4};
  gps_source{file_idx} = flight_list{flight_idx,5};
  % No radar-to-GPS clock sync: PASIN record times come from the UTC time stamp
  % in each 20 s file name plus the pulse counter (preprocess_task_bas.m).
  sync_flag{file_idx} = 0;
end

%% gps_create
% =====================================================================
gps_create;

%% GRS80 -> WGS84 (as gps_create_2019_Antarctica_TObas.m does for BAS files)
% =====================================================================
% BAS positions are ITRF2014 on GRS80; the change is ~0.1 mm, kept for
% consistency with the season's other gps files.
physical_constants;
for file_idx = 1:length(out_fns)
  out_fn = fullfile(gps_path,out_fns{file_idx});
  gps = load(out_fn);
  [x,y,z] = geodetic2ecef(gps.lat/180*pi, gps.lon/180*pi, gps.elev, GRS80.ellipsoid);
  [gps.lat,gps.lon,gps.elev] = ecef2geodetic(x, y, z, WGS84.ellipsoid);
  gps.lat = gps.lat*180/pi;
  gps.lon = gps.lon*180/pi;
  save(out_fn,'-append','-struct','gps','lat','lon','elev');
  fprintf('%s: %s to %s UTC\n', out_fns{file_idx}, ...
    datestr(epoch_to_datenum(gps.gps_time(1)-utc_leap_seconds(gps.gps_time(1)))), ...
    datestr(epoch_to_datenum(gps.gps_time(end)-utc_leap_seconds(gps.gps_time(end)))));
  % Gaps longer than 1 s (the file is 1 Hz or faster), to check the radar
  % windows are covered.
  dt = diff(gps.gps_time);
  gap_idxs = find(dt > 1.5);
  fprintf('  %d samples, median interval %.3f s, %d gaps > 1.5 s\n', ...
    length(gps.gps_time), median(dt), length(gap_idxs));
  for gap_idx = gap_idxs(:).'
    fprintf('  gap %.1f s from %s UTC\n', dt(gap_idx), ...
      datestr(epoch_to_datenum(gps.gps_time(gap_idx)-utc_leap_seconds(gps.gps_time(gap_idx)))));
  end
end
