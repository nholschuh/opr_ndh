function xls_fn = param_txt_to_xls(txt_fns,xls_fn,varargin)
% xls_fn = param_txt_to_xls(txt_fns,xls_fn,'Name',value,...)
%
% Writes the parameter rows that preprocess prints into a parameter
% spreadsheet, either adding them to an existing spreadsheet or creating a
% new one, so they need not be pasted in by hand.
%
% preprocess writes one text file per day, opr_tmp/param/RADAR/SEASON/
% YYYYMMDD.txt, holding a block for each worksheet: a banner with the sheet
% name, a field-name line ("Day 1 ..."), a field-type line ("YYYYMMDD
% Segment ...") and one tab-separated row per segment. Those columns come
% from the spreadsheet's own header rows, so each block maps column for
% column onto its sheet.
%
% For every sheet, the rows from the text files are merged with any rows
% already in the sheet, keyed on day_seg, sorted by day_seg, and written as
% one block starting just below the sheet's field-type row. read_param_xls
% needs every sheet to list the same segments in the same order as cmd, and
% sorting each sheet keeps them in step. Rows are only ever added or
% replaced, never removed, so the block never ends above old content.
%
% Values are written by column type: 't' columns as text, 'r' and 'b'
% columns as numbers when the value is a plain number and as text (a MATLAB
% expression such as [1 2] or @fn, evaluated on reading) otherwise, Date and
% Segment as numbers. Empty values leave the cell empty.
%
% txt_fns: char or cell array of preprocess text files (several days may be
%   given at once)
% xls_fn: spreadsheet to write. If it exists, rows are added to it in place
%   and its formatting is kept. If it does not, it is created.
%
% Name-value options:
%  'template': spreadsheet whose header rows are copied when xls_fn is
%    created (its segment rows are not copied). Default '': the header rows
%    are built from the field-name and field-type lines in the text files.
%  'radar', 'season': written into the cmd sheet's Radar and Season rows
%    when xls_fn is created. Default: taken from the text file's path
%    (.../param/RADAR/SEASON/YYYYMMDD.txt).
%  'overwrite': true (default) to replace rows whose day_seg is already in
%    the sheet; false to stop with an error instead.
%  'check': true (default) to read the result back with read_param_xls,
%    when that function is on the path, and report the segments it finds.
%
% Errors, before anything is written, if a sheet's field names do not
% match the text file's, if a text file has no rows (the spreadsheet could
% not be read when preprocess ran) or if a block is malformed.
%
% Example:
%  txt_dir = fileparts(opr_filename_opr_tmp(param,'','param','x.txt'));
%  param_txt_to_xls({fullfile(txt_dir,'20191226.txt'),fullfile(txt_dir,'20191227.txt')}, ...
%    opr_filename_param('rds_param_2019_Antarctica_TObas.xlsx'));
%
% Author: Nick Holschuh / Claude
%
% See also: preprocess, read_param_xls, read_param_xls_print

%% Options
opts = struct('template','','radar','','season','','overwrite',true,'check',true);
if mod(length(varargin),2)
  error('Options must be name-value pairs.');
end
for idx = 1:2:length(varargin)
  name = lower(varargin{idx});
  if ~isfield(opts,name)
    error('Unknown option %s.', varargin{idx});
  end
  opts.(name) = varargin{idx+1};
end
if ischar(txt_fns)
  txt_fns = {txt_fns};
end

%% Read the text files into one set of sheets
sheets = struct('name',{},'fields',{},'types',{},'rows',{});
for file_idx = 1:length(txt_fns)
  blocks = parse_param_txt(txt_fns{file_idx});
  for block = blocks
    sheet_idx = find(strcmp({sheets.name},block.name));
    if isempty(sheet_idx)
      sheets(end+1) = block;
    elseif ~isequal(sheets(sheet_idx).fields,block.fields) || ~isequal(sheets(sheet_idx).types,block.types)
      error('Sheet %s has different columns in %s than in the earlier text files.', block.name, txt_fns{file_idx});
    else
      sheets(sheet_idx).rows = [sheets(sheet_idx).rows; block.rows];
    end
  end
end
if isempty(sheets)
  error('No worksheet blocks found in the text files.');
end
empty_sheets = {sheets(cellfun(@isempty,{sheets.rows})).name};
if ~isempty(empty_sheets)
  error(['No segment rows for sheet(s) %s. preprocess prints rows only when it can read the', ...
    ' spreadsheet''s header rows; check that opr_filename_param finds the spreadsheet and rerun it.'], ...
    strjoin(empty_sheets,', '));
end

% cmd, records, qlook, sar, array, radar, post first, then the others in file order
standard = {'cmd','records','qlook','sar','array','radar','post'};
[~,order] = sort(cellfun(@(x) sheet_rank(x,standard),{sheets.name}));
sheets = sheets(order);

%% Header rows and existing segment rows for each sheet
new_file = ~exist(xls_fn,'file');
[radar,season] = radar_season_from_path(txt_fns{1});
if ~isempty(opts.radar); radar = opts.radar; end
if ~isempty(opts.season); season = opts.season; end
if new_file
  if ~isempty(opts.template)
    template_sheets = sheetnames(opts.template);
  end
else
  file_sheets = sheetnames(xls_fn);
end

blocks = cell(1,length(sheets));
starts = zeros(1,length(sheets));
headers = cell(1,length(sheets));
for sheet_idx = 1:length(sheets)
  s = sheets(sheet_idx);
  header = [];
  old_rows = cell(0,2+length(s.fields));
  if new_file && ~isempty(opts.template) && any(strcmp(template_sheets,s.name))
    raw = read_sheet(opts.template,s.name);
    hdr_row = find_header_row(raw,opts.template,s.name);
    check_fields(raw(hdr_row,:),s,opts.template);
    header = raw(1:hdr_row+1,:);
  elseif ~new_file && any(strcmp(file_sheets,s.name))
    raw = read_sheet(xls_fn,s.name);
    hdr_row = find_header_row(raw,xls_fn,s.name);
    check_fields(raw(hdr_row,:),s,xls_fn);
    old_rows = raw(hdr_row+2:end,:);
    old_rows = old_rows(~cellfun(@is_blank,old_rows(:,1)),:);
    starts(sheet_idx) = hdr_row+2;
  end
  if isempty(header) && starts(sheet_idx) == 0
    % New sheet: header rows from the text file. cmd carries Version,
    % Radar and Season rows above its field names; the others have the
    % field names in row 1 (with 1 in column B, as in the CReSIS sheets).
    if strcmp(s.name,'cmd')
      header = {'Version','4.0';'Radar',radar;'Season',season};
      header = [header, cell(3,length(s.fields))];
      header(end+1,:) = [{'Date',[]}, s.fields];
    else
      header = [{'Date',1}, s.fields];
    end
    header(end+1,:) = [{'YYYYMMDD','Segment'}, s.types];
  end
  if ~isempty(header)
    if strcmp(s.name,'cmd')
      header = set_header_value(header,'Radar',radar);
      header = set_header_value(header,'Season',season);
    end
    headers{sheet_idx} = header;
    starts(sheet_idx) = size(header,1)+1;
  end

  %% Merge: new rows replace old rows of the same day_seg, then sort
  ncols = max(size(old_rows,2),2+length(s.fields));
  old_rows(:,end+1:ncols) = {[]};
  old_keys = cellfun(@day_seg_key,old_rows(:,1),old_rows(:,2),'UniformOutput',false);
  new_rows = cell(size(s.rows,1),ncols);
  for row = 1:size(s.rows,1)
    new_rows(row,1:2) = {str2double(s.rows{row,1}), str2double(s.rows{row,2})};
    for col = 1:length(s.fields)
      new_rows{row,2+col} = cell_value(s.rows{row,2+col},s.types{col},s.name,s.fields{col});
    end
  end
  new_keys = cellfun(@day_seg_key,new_rows(:,1),new_rows(:,2),'UniformOutput',false);
  if length(unique(new_keys)) < length(new_keys)
    error('Sheet %s: the text files contain the same segment more than once.', s.name);
  end
  replaced = ismember(old_keys,new_keys);
  if any(replaced) && ~opts.overwrite
    error('Sheet %s already has segment(s) %s; pass ''overwrite'',true to replace them.', ...
      s.name, strjoin(old_keys(replaced),', '));
  end
  rows = [old_rows(~replaced,:); new_rows];
  keys = [old_keys(~replaced); new_keys];
  [keys,order] = sort(keys);
  blocks{sheet_idx} = rows(order,:);
  sheets(sheet_idx).keys = keys;
  fprintf('  %-16s %d segment rows (%d new, %d replaced, %d kept)\n', s.name, length(keys), ...
    sum(~ismember(new_keys,old_keys)), sum(replaced), sum(~replaced));
end

% Every sheet must hold the same segments as cmd
cmd_idx = find(strcmp({sheets.name},'cmd'));
if ~isempty(cmd_idx)
  for sheet_idx = 1:length(sheets)
    if ~isequal(sheets(sheet_idx).keys,sheets(cmd_idx).keys)
      warning(['Sheet %s does not hold the same segments as cmd; read_param_xls will fail until', ...
        ' they match.'], sheets(sheet_idx).name);
    end
  end
end

%% Write
% Fonts, fills and other sheets are kept; column widths are fitted only in a
% new file, so an existing file keeps its own.
for sheet_idx = 1:length(sheets)
  if ~isempty(headers{sheet_idx})
    writecell(headers{sheet_idx},xls_fn,'Sheet',sheets(sheet_idx).name,'Range','A1', ...
      'AutoFitWidth',new_file);
  end
  writecell(blocks{sheet_idx},xls_fn,'Sheet',sheets(sheet_idx).name, ...
    'Range',sprintf('A%d',starts(sheet_idx)),'AutoFitWidth',new_file);
end
if new_file
  fprintf('Created %s\n', xls_fn);
else
  fprintf('Updated %s\n', xls_fn);
end

%% Read back
if opts.check && exist('read_param_xls','file')
  % a column: read_param_xls takes a row {sheet, new_name} as a rename
  generic_ws = setdiff({sheets.name},standard,'stable').';
  params = read_param_xls(xls_fn,'',generic_ws);
  fprintf('read_param_xls reads %d segments: %s\n', length(params), strjoin({params.day_seg},' '));
end

end

%% ========================================================================
function blocks = parse_param_txt(fn)
% Blocks of a preprocess parameter text file
blocks = struct('name',{},'fields',{},'types',{},'rows',{});
lines = splitlines(fileread(fn));
lines = regexprep(lines,'</?strong>','');
is_banner = ~cellfun(@isempty,regexp(lines,'^=+\s*$','once'));
idx = 1;
while idx <= length(lines)
  if is_banner(idx) && idx+2 <= length(lines) && is_banner(idx+2)
    blocks(end+1).name = strtrim(lines{idx+1});
    blocks(end).fields = {};
    blocks(end).types = {};
    blocks(end).rows = cell(0,2);
    idx = idx+3;
    continue;
  end
  if ~isempty(blocks) && ~isempty(lines{idx})
    parts = regexp(lines{idx},'\t','split');
    if strcmp(parts{1},'Day')
      blocks(end).fields = strip_trailing_empty(parts(3:end));
    elseif strcmp(parts{1},'YYYYMMDD')
      blocks(end).types = parts(3:end);
      blocks(end).types = blocks(end).types(1:min(end,length(blocks(end).fields)));
    elseif ~isempty(regexp(parts{1},'^\d{8}$','once'))
      nf = length(blocks(end).fields);
      if isempty(blocks(end).fields) || length(blocks(end).types) ~= nf
        error('%s: sheet %s has a segment row before complete field-name and field-type lines.', fn, blocks(end).name);
      end
      if length(parts) > 2+nf && any(~cellfun(@isempty,parts(3+nf:end)))
        error('%s: sheet %s row %s_%s has more values than columns.', fn, blocks(end).name, parts{1}, parts{2});
      end
      parts(end+1:2+nf) = {''};
      blocks(end).rows(end+1,1:2+nf) = parts(1:2+nf);
    end
  end
  idx = idx+1;
end
end

function c = strip_trailing_empty(c)
last = find(~cellfun(@isempty,c),1,'last');
c = c(1:last);
end

function raw = read_sheet(fn,name)
% Whole sheet from A1, missing cells as []
raw = readcell(fn,'Sheet',name,'Range','A1');
raw(cellfun(@(x) isa(x,'missing'),raw)) = {[]};
end

function hdr_row = find_header_row(raw,fn,name)
hdr_row = find(cellfun(@(x) ischar(x) && strcmp(x,'Date'),raw(:,1)),1);
if isempty(hdr_row) || hdr_row+1 > size(raw,1)
  error('%s sheet %s: no "Date" field-name row with a field-type row below it.', fn, name);
end
end

function check_fields(name_row,s,fn)
% The sheet's field names (column C on) must be the text file's
sheet_fields = name_row(3:end);
sheet_fields(cellfun(@isempty,sheet_fields)) = {''};
sheet_fields = strip_trailing_empty(cellfun(@num2str,sheet_fields,'UniformOutput',false));
if ~isequal(sheet_fields,s.fields)
  n = min(length(sheet_fields),length(s.fields));
  first = find(~strcmp(sheet_fields(1:n),s.fields(1:n)),1);
  if isempty(first); first = n+1; end
  error(['%s sheet %s: field names differ from the text file''s from column %d on (%s in the sheet,', ...
    ' %s in the text file). The text file must come from a preprocess run that read this sheet layout.'], ...
    fn, s.name, first+2, field_or_none(sheet_fields,first), field_or_none(s.fields,first));
end
end

function str = field_or_none(c,idx)
if idx <= length(c); str = c{idx}; else; str = 'nothing'; end
end

function header = set_header_value(header,label,value)
if isempty(value); return; end
row = find(cellfun(@(x) ischar(x) && strcmp(x,label),header(:,1)),1);
if ~isempty(row)
  header{row,2} = value;
end
end

function value = cell_value(str,type,sheet_name,field_name)
% Spreadsheet value for one printed field
if isempty(str)
  value = [];
  return;
end
if any(type(1) == 'ac') && length(type) >= 2
  base = type(2);
else
  base = type(1);
end
if base == 't'
  value = str;
  if ~isnan(str2double(str))
    warning(['Sheet %s field %s: text value "%s" looks like a number; read_param_xls will', ...
      ' refuse it unless it is changed (e.g. a leading filesep for a folder name).'], sheet_name, field_name, str);
  end
else
  num = str2double(str);
  if ~isnan(num) && isreal(num) && ~isempty(regexp(strtrim(str),'^[-+]?[\d.]+([eE][-+]?\d+)?$','once'))
    value = num;
  else
    value = str;
  end
end
end

function key = day_seg_key(day,seg)
if ischar(day)
  key = day;
else
  key = sprintf('%08.0f_%02.0f',day,seg);
end
end

function tf = is_blank(x)
tf = isempty(x) || (ischar(x) && isempty(strtrim(x)));
end

function rank = sheet_rank(name,standard)
rank = find(strcmp(standard,name),1);
if isempty(rank); rank = length(standard)+1; end
end

function [radar,season] = radar_season_from_path(fn)
parts = regexp(fileparts(fn),'[/\\]','split');
radar = ''; season = '';
if length(parts) >= 3 && strcmp(parts{end-2},'param')
  radar = parts{end-1};
  season = parts{end};
end
end
