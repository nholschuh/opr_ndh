# opr_ndh

Personal Open Polar Radar (OPR) functions for Nick Holschuh (Amherst College).

This repository sits beside the `opr` clone, at `<base_dir>/opr_ndh`. Nothing in
`opr/matlab/` is ever edited, so `git pull` in the `opr` clone is always clean. Functions
here take precedence instead because the startup script adds this directory to the MATLAB
path *after* the toolbox, and `addpath` prepends. See `STARTUP_SETUP.md` for the
startup-script changes that make that happen, and for the version of `opr` these functions
require.

## Layout

| Directory | Contents |
|---|---|
| `missions/` | Season default-parameter files, mirroring `opr/matlab/missions/` |
| `opr_support/` | Overrides of toolbox support functions, mirroring `opr/matlab/opr_support/` |
| `processing/` | New processing stages and their user-editable `run_*.m` templates, mirroring `opr/matlab/processing/` |
| `utility/` | Small helpers used by more than one stage |

Both are added to the MATLAB path recursively, so the split is for humans only. Function
names still have to be unique across the whole path.

## Contents

| File | Purpose |
|---|---|
| `example_startup.m` | KU startup file, with `opr_ndh` added to the path last so its functions take precedence (see `STARTUP_SETUP.md`) |
| `processing/along_track_sampling.m` | Along-track trace spacing and record rate of the raw data for one segment, measured from the records file |
| `processing/run_along_track_sampling.m` | Runs the above over whole seasons and writes a summary table |
| `processing/delay_doppler.m` | Delay-Doppler product from the full raw data, posted on the CSARP_standard traces (read from the SAR stage's `sar_coord.mat`), with a `Doppler` struct laid out like `Tomo`; `plan_only` mode sizes the work without loading data |
| `processing/run_delay_doppler.m` | Template for running the above on its own |
| `processing/delay_doppler_task.m` | Cluster task: the delay-Doppler product for one frame |
| `processing/delay_doppler_batch.m` | Builds a cluster batch with one delay-Doppler task per frame, sized from the plan |
| `processing/delay_doppler_tomo.m` | Shared engine: delay-Doppler product plus the three 3D array products on identical settings and traces |
| `processing/delay_doppler_tomo_check.m` | Runs the acceptance checks on every listed frame |
| `processing/run_delay_doppler_tomo.m` | **Local** run script: delay-Doppler in this session, 3D products through `array` |
| `processing/run_delay_doppler_tomo_cluster.m` | **Cluster** run script: takes day_seg / day_seg_frame lists and farms out every product |
| `processing/delay_doppler_collate.m` | The delay-Doppler counterpart of `tomo.collate`: builds one `delay_doppler_collate_task` per frame |
| `processing/delay_doppler_collate_task.m` | Cluster task: fuses the waveform images, then predicts and tracks the ice surface and bed in every Doppler bin |
| `processing/delay_doppler_fuse.m` | Vertical image fuse for the delay-Doppler product, ported from `tomo.fuse_images` (same `img_comb` rule) |
| `processing/tomo_doppler_collate.m` | Shared engine: `tomo.collate` on each of the three 3D products plus `delay_doppler_collate`, with a layer preflight and DEM pre-fetch |
| `processing/tomo_collate_batch.m` | Builds the same batch as `tomo.collate` for any array method; upstream stops on standard/MVDR products (and in rerun_only mode) |
| `processing/tomo_doppler_collate_check.m` | Checks that the collated 3D set still shares Time and GPS_time, and that the delay-Doppler surfaces sit on the same traces |
| `run/run_tomo_doppler_frames_collate.m` | Step 3 for the frames in `tomo_doppler_frames_list`: runs the two collates above on the cluster |
| `run/run_PASIN2019_Step1_Preprocess.m` | PASIN-2 T09A/T10A (2019_Antarctica_TObas, along the GHOST ApRES line), step 1: inspects the raw files, then preprocess; paste its rows into `opr_params_ndh/rds_param_2019_Antarctica_TObas.xlsx` |
| `run/run_PASIN2019_Step2_GPS.m` | Step 2: BAS TerraPOS solutions to `gps_20191226_T09.mat` / `gps_20191227_T10.mat` (not the season's `gps_YYYYMMDD.mat`, which T07's accum data already uses) |
| `run/run_PASIN2019_Step3_RecordsQlook.m` | Step 3: records, 10 km frames, qlook surface |
| `run/run_PASIN2019_Step4_SarArray.m` | Step 4: fk SAR at 1 m and `standardphase` array on the frames near the ApRES line, HH and VV kept separate |
| `run/run_PASIN2019_Overnight_StandardMusic.m` | Whole 2019/20 PASIN season in one blocking run: flight inventory, preprocess of days not in the sheet (days with more than one flight first linked into per-day board folders), gps files from every BAS navigation file, gps file chosen per segment by time coverage, missing records, deletion of products made with earlier frames, straight-line frames, then qlook, fk SAR, a `standard` and a MUSIC 3D (`tomo_en`) array product on every mapped receiver (both wings, plus belly where recorded) |
| `run/run_StandardPhase_2009TO_ThwaitesApRES.m` | The same SAR/array recipe for the 2009_Antarctica_TO MCoRDS passes near the ApRES line |
| `utility/dd_resample_angle.m` | Averages the native Doppler bins (linear power) onto the Nsv look directions of the 3D array products |
| `utility/dd_ray_twtt.m` | Ray casting in the flight-line plane: surface and bed travel time for each Doppler look direction, from the along-track 2D picks |
| `utility/select_day_seg_frms.m` | Enables exactly the segments and frames named in a `YYYYMMDD_SS` / `YYYYMMDD_SS_FFF` list |
| `processing/lever_arm.m` | Override of the toolbox function: upstream (origin/main `cae962a5`) plus a `2019_Antarctica_TObas` rds block for BAS PASIN-2. The GPS antenna's position in the aircraft frame is assumed; see the block's comments |
| `opr_support/preprocess_task_bas.m` | Override of the toolbox function: accepts the 2019 PASIN file layout (one samples x records matrix named e.g. `C1`, no pulse counter, so records are spaced `param.preprocess.bas_pri_step` = 125 PRIs apart, 8 ms), reuses existing temporary headers when `reuse_tmp_files` is true, and fixes the single-record-file check (upstream tests an undefined `Mx`) |
| `opr_support/read_param_xls_print_headers.m` | Override of the toolbox function: upstream (origin/main `cae962a5`) reading the worksheet as `read_param_xls_generic` does (`sheetnames` + `readtable`) instead of `xlsfinfo` + `xlsread` 'basic', which without Excel cannot read .xlsx files written by openpyxl or MATLAB; preprocess otherwise warns "Sheet cmd not found" and prints no parameter rows |
| `processing/data_load.m` | Override of the toolbox function: upstream (origin/main `cae962a5`) except that a BAS (version 414) file without `s` has its single matrix renamed to `s` on load |
| `processing/records_create_sync.m` | Override of the toolbox script: upstream (origin/main `c41b6513`) except that for BAS (version 414) each board is aligned to board 1 by file start time, with records a board lacks set to offset -2^31 (bad), instead of requiring every board to hold identical records |
| `missions/default_radar_params_2019_Antarctica_TObas_rds.m` | Preprocess defaults for 2019/20 ITGC PASIN-2, from the 2016 TObas file: maps the receivers passed in (default both wings; belly boards added when 5-8 are passed, for days it recorded) under the board names passed in (default `Port`/`Belly`/`Star`; the folder names on disk for one-flight days), separate HH (port) and VV (starboard) co-pol images, no frames from records_create. Run scripts are `run/run_PASIN2019_*.m` |
| `utility/opr_filename_param.m` | Override of the toolbox function: looks for parameter spreadsheets in `gRadar.param_path_ndh` before `gRadar.param_path` |
| `utility/get_filenames.m` | Override of the toolbox function: upstream (origin/main `21637c17`) except that `find` uses `-xtype`, so symbolic links to files are listed (needed only for the per-day link folders of multi-flight days) |
| `utility/pasin_flight_inventory.m` | Lists PASIN flights from their `<flight>_<Port|Star|Belly>` folders (any letter case): start/stop time, UTC day, files per board, and the receivers recorded with all five waveforms |
| `utility/pasin_make_gps.m` | Makes `gps_bas_<name>.mat` from every BAS TerraPOS `*.txt` (header length detected, GNSS-only files flagged) and returns each file's UTC coverage |
| `utility/frames_straight_lines.m` | Writes a frames file with one frame per straight flight line (turns split between neighbouring lines, or given to the next or previous one), from the track heading in the records file; optional maximum frame length |
| `utility/param_txt_to_xls.m` | Writes the parameter rows preprocess prints (`opr_tmp/param/RADAR/SEASON/YYYYMMDD.txt`) into a parameter spreadsheet: adds them to an existing one, replacing rows of the same segment and keeping every sheet sorted by segment, or creates a new one from the text files' header lines or a template; reads the result back with `read_param_xls` |
| `utility/tomo_set_check.m` | Acceptance checks for one frame of a standard/MVDR/MUSIC 3D set: Nsv, method, shared grids, MVDR covariance support and positivity, MUSIC floor, and trace alignment with 2D products |

**The three 3D products** are three `array` runs on the same SAR data that differ only in
`method` and `out_path`, each keeping its look-direction axis in `Tomo.img`. Default
directories are `standard3D_ndh`, `mvdr3D_ndh` and `music3D_ndh`. Never give one a bare
method name as its `out_path`, or it overwrites the posted 2D product of that name. MVDR
also needs `param.array.DCM` set wide enough for its covariance to invert; the run script
refuses to start otherwise.

**What a delay-Doppler "surface" is.** `Doppler.theta` is the along-track squint, orthogonal
to the cross-track DOA axis of `Tomo`, so `tomo.add_dem_icemask`'s DEM ray-cast does not
apply. `delay_doppler_collate` instead casts each Doppler look direction (squint plus the
platform climb over the aperture) in the vertical plane of the flight line, against the
along-track surface and bed profiles built from the 2D picks of the frame and its neighbours,
with refraction at the surface. That gives an Ndop by Nx travel-time grid for each interface,
the same shape as the Nsv by Nx grids `tomo.track_surface` works on, and TRW-S
(`tomo.trws2`) then tracks each interface within a window of the prediction. The output
records where every ray met the bed, so returns from one bed point seen at different angles
from different traces can be gathered. The prediction is the leading edge from the flight-line
plane; energy from the rest of each iso-Doppler cone arrives later.

Run `along_track_sampling` on a season before `delay_doppler`. It reports the raw
along-track spacing, which sets how much angle span the delay-Doppler product can reach:
the full plus or minus 90 degrees needs a raw spacing of a quarter wavelength or finer.

`delay_doppler` is deliberately not named `doppler`. Upstream has its own `doppler.m`
stage that collapses the spectrum to its centroid peak and writes a 2D echogram. This one
keeps the whole cube. Note also that upstream's `doppler` stage does not currently run at
all: `doppler_task.m` still calls `ct_output_dir`, `ct_filename_out`, `ct_save`, and
`param.ct_file_lock`, none of which survived the `ct_` to `opr_` rename.

## Working on more than one computer

The radar data does not live on the development machine. Write and commit here, then on
the data machine:

```bash
git clone git@github.com:nholschuh/opr_ndh.git
git -C opr_ndh pull      # on every subsequent visit
```

Then point the startup at it as described in `STARTUP_SETUP.md`.
