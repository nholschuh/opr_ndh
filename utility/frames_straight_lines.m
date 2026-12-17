function frames = frames_straight_lines(param,param_override,opts,records)
% frames = frames_straight_lines(param,param_override,opts,records)
%
% opr_ndh addition (no upstream equivalent). Makes a segment's frames file
% with one frame per straight flight line instead of fixed-length frames:
% each frame is one continuous straight line plus the turns on either side of
% it, split between neighbouring lines (or given whole to the following or
% preceding line, opts.turn_split). The file has the same fields as
% frames_autogenerate writes, so qlook/sar/array use it unchanged.
%
% How lines are found: the track is resampled every opts.ds m along track, its
% heading (from the positions, not the INS) is smoothed over
% opts.heading_smooth_m, and points turning slower than opts.turn_rate
% (deg/km) are "straight". Straight runs shorter than opts.min_straight_m are
% not lines. Two lines separated by a heading change smaller than
% opts.min_turn_deg (a dogleg at a waypoint) are one line. Lines longer than
% opts.max_frame_m are split into equal parts.
%
% param: one segment's parameter structure (read_param_xls)
% param_override: merged into param; include gRadar (as master does), e.g.
%   merge_structs(gRadar,param_override)
% opts: optional struct; fields and defaults:
%   .ds = 50                  m, resampling interval
%   .heading_smooth_m = 1000  m, moving-average window on heading
%   .turn_rate = 5            deg/km; a rate-1 turn at 60 m/s is ~17 deg/km
%   .min_straight_m = 3000    m
%   .min_turn_deg = 20        deg
%   .turn_split = 'mid'       'mid': turn split where the heading is halfway
%                             'next': whole turn starts the following frame
%                             'prev': whole turn ends the preceding frame
%   .max_frame_m = inf        m; split longer lines into equal parts
%   .save = true              false: return frames without writing the file
%   .backup = true            copy an existing frames file to
%                             frames_<day_seg>_prev_<yyyymmdd_HHMMSS>.mat first
% records: optional records structure (lat, lon, gps_time); loaded from the
%   records file when empty or absent
%
% Example:
%   global gRadar;
%   frames_straight_lines(param,merge_structs(gRadar,param_override));
%
% Nick Holschuh / Claude, 2026-12-17

%% Setup
% =====================================================================
if ~exist('param_override','var') || isempty(param_override)
  param_override = [];
end
param = merge_structs(param,param_override);
if ~exist('opts','var') || isempty(opts)
  opts = struct();
end
defaults = struct('ds',50,'heading_smooth_m',1000,'turn_rate',5, ...
  'min_straight_m',3000,'min_turn_deg',20,'turn_split','mid', ...
  'max_frame_m',inf,'save',true,'backup',true);
default_fields = fieldnames(defaults);
for field_idx = 1:length(default_fields)
  if ~isfield(opts,default_fields{field_idx}) || isempty(opts.(default_fields{field_idx}))
    opts.(default_fields{field_idx}) = defaults.(default_fields{field_idx});
  end
end

fprintf('=====================================================================\n');
fprintf('%s: %s (%s)\n', mfilename, param.day_seg, datestr(now));
fprintf('=====================================================================\n');

if ~exist('records','var') || isempty(records)
  records = records_load(param,'lat','lon','gps_time');
end
Nx = length(records.gps_time);

%% Heading along track
% =====================================================================
along_track = geodetic_to_along_track(records.lat,records.lon);
[at_unique,unique_idxs] = unique(along_track);
s = 0:opts.ds:at_unique(end);
if length(s) < 3
  error('%s: track is only %.0f m long.', param.day_seg, at_unique(end));
end
lat = interp1(at_unique,records.lat(unique_idxs),s);
lon = interp1(at_unique,records.lon(unique_idxs),s);
% Local east/north steps (m); the heading is relative to the local meridian
dn = diff(lat)*111132.954;
de = angle(exp(1i*diff(lon)/180*pi))*180/pi .* 111412.84.*cosd((lat(1:end-1)+lat(2:end))/2);
heading = unwrap(atan2(de,dn))*180/pi;         % deg, one per interval
heading = [heading heading(end)];              % one per resampled point
win = max(1,round(opts.heading_smooth_m/opts.ds));
heading_smooth = movmean(heading,win);
turn_rate = [0 diff(heading_smooth)]/(opts.ds/1e3); % deg/km

%% Straight lines
% =====================================================================
is_straight = abs(turn_rate) < opts.turn_rate;
d_straight = diff([false is_straight false]);
run_start = find(d_straight == 1);
run_stop = find(d_straight == -1) - 1;
keep = (run_stop-run_start)*opts.ds >= opts.min_straight_m;
run_start = run_start(keep);
run_stop = run_stop(keep);

% Merge lines whose heading changes by less than min_turn_deg across the gap
line_idx = 1;
while line_idx < length(run_start)
  turn_deg = heading_smooth(run_start(line_idx+1)) - heading_smooth(run_stop(line_idx));
  if abs(turn_deg) < opts.min_turn_deg
    run_stop(line_idx) = run_stop(line_idx+1);
    run_start(line_idx+1) = [];
    run_stop(line_idx+1) = [];
  else
    line_idx = line_idx + 1;
  end
end

%% Frame boundaries (along-track distance, m)
% =====================================================================
if isempty(run_start)
  warning('%s: no straight line found; the whole segment is one frame.', param.day_seg);
  breaks = 0;
  turn_deg_all = [];
else
  breaks = zeros(1,length(run_start));
  turn_deg_all = zeros(1,length(run_start)-1);
  for line_idx = 2:length(run_start)
    gap = run_stop(line_idx-1):run_start(line_idx);
    h0 = heading_smooth(gap(1));
    h1 = heading_smooth(gap(end));
    turn_deg_all(line_idx-1) = h1 - h0;
    switch opts.turn_split
      case 'next'
        break_idx = gap(1);
      case 'prev'
        break_idx = gap(end);
      otherwise
        % First point past halfway through the heading change
        frac = (heading_smooth(gap)-h0)/(h1-h0);
        break_idx = gap(find(frac >= 0.5,1));
        if isempty(break_idx)
          break_idx = gap(round(end/2));
        end
    end
    breaks(line_idx) = s(break_idx);
  end
  breaks(1) = 0;
end

% Split frames longer than max_frame_m into equal parts
frame_ends = [breaks(2:end) along_track(end)];
new_breaks = [];
for frm = 1:length(breaks)
  frame_len = frame_ends(frm) - breaks(frm);
  num_parts = max(1,ceil(frame_len/opts.max_frame_m));
  new_breaks = [new_breaks breaks(frm) + (0:num_parts-1)*frame_len/num_parts];
end
breaks = new_breaks;

%% Frame start records
% =====================================================================
frames = [];
frames.frame_idxs = zeros(1,length(breaks));
for frm = 1:length(breaks)
  frames.frame_idxs(frm) = find(along_track >= breaks(frm),1);
end
frames.frame_idxs(1) = 1;
frames.frame_idxs = unique(frames.frame_idxs);
Nfrms = length(frames.frame_idxs);

frames.gps_time = [records.gps_time(frames.frame_idxs), records.gps_time(end)];
frames.notes = cell(1,Nfrms);
frames.quality = zeros(1,Nfrms);
frames.proc_mode = zeros(1,Nfrms);
frames.Nx = Nx;
frames.param.day_seg = param.day_seg;
frames.param.season_name = param.season_name;
frames.param.radar_name = param.radar_name;
if isfield(param,'sw_version')
  frames.param.sw_version = param.sw_version;
end
frames.param.frames_straight_lines = opts;

%% Summary
% =====================================================================
frame_stop = [frames.frame_idxs(2:end)-1 Nx];
fprintf('%d straight lines -> %d frames (turn_split ''%s'', max_frame_m %g)\n', ...
  length(run_start), Nfrms, opts.turn_split, opts.max_frame_m);
fprintf('  turns between lines (deg): %s\n', mat2str(round(turn_deg_all)));
fprintf('  frm   start km   length km   duration min\n');
for frm = 1:Nfrms
  fprintf('  %3d   %8.1f   %9.1f   %12.1f\n', frm, along_track(frames.frame_idxs(frm))/1e3, ...
    (along_track(frame_stop(frm))-along_track(frames.frame_idxs(frm)))/1e3, ...
    (records.gps_time(frame_stop(frm))-records.gps_time(frames.frame_idxs(frm)))/60);
end

%% Save
% =====================================================================
if ~opts.save
  return;
end
frames_fn = opr_filename_support(param,'','frames');
frames_fn_dir = fileparts(frames_fn);
if ~exist(frames_fn_dir,'dir')
  mkdir(frames_fn_dir);
end
if exist(frames_fn,'file')
  if opts.backup
    [~,frames_name] = fileparts(frames_fn);
    backup_fn = fullfile(frames_fn_dir,sprintf('%s_prev_%s.mat',frames_name,datestr(now,'yyyymmdd_HHMMSS')));
    copyfile(frames_fn,backup_fn);
    fprintf('  Previous frames copied to %s\n', backup_fn);
  end
  % Errors (or asks) if the existing file is locked
  opr_file_lock_check(frames_fn,3);
end
if isfield(param,'opr_file_lock') && param.opr_file_lock
  frames.file_version = '1L';
else
  frames.file_version = '1';
end
frames.file_type = 'frames';
fprintf('  Saving %s (%s)\n', frames_fn, datestr(now));
opr_save(frames_fn,'-struct','frames');
