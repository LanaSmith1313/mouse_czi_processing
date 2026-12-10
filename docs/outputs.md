# Outputs

[← README](../README.md)

## Results folder (`--outdir`)

For `--outdir <outdir>` and a brain `MS181`:

```
<outdir>/
├── MS181/
│   ├── MS181_unregistered.xml          # BigStitcher dataset before stitching (tiles at stage positions)
│   ├── MS181_registered.xml            # BigStitcher dataset after alignment + ICP
│   ├── ch0/<name>_C0.tiff              # fused channel 0
│   ├── ch1/<name>_C1.tiff              # fused channel 1
│   ├── registration/
│   │   ├── MS181_atlas<atlas>_bending_energy_weight<x>_grid_spacing<y>_smoothing_sigma_floating<z>/
│   │   │                               # one folder per run of the sweep (brainreg output)
│   │   └── registration_qc/            # scores of all runs, verdict, figures
│   ├── best_registration/              # the chosen run, its figure, registration_choice.json
│   └── detection/
│       └── <version>/                  # one folder per detector
│           ├── ch1.csv                 # cells: z,y,x in full-resolution voxels
│           ├── atlas.points            # cells in atlas space
│           ├── downsampled.points      # cells in the downsampled (registration) space
│           ├── all_points.csv          # every cell with its atlas coordinates and region
│           ├── summary.csv             # cell counts per atlas region
│           ├── detection_run.json      # how the cells were detected
│           ├── detection_info.json     # detection + atlas mapping + registration used
│           └── registration_choice.json
└── pipeline_info/
    └── <run name>/
        ├── params.json                 # every parameter of that run
        └── software_versions.txt       # pipeline commit, Nextflow, container, Fiji plugins, Python packages
```

Opening the XMLs in BigStitcher / BigDataViewer shows the raw data with the stitching applied. They point to the original input file.

The fused TIFFs are in the orientation of the raw data (or ASR with `reorient_to_asr`), at the raw voxel size × `fusion_config.downsample`.

For the registration files (`registered_atlas.tiff`, `deformation_field_*.tiff`, `volumes.csv`, …) see the [brainreg documentation](https://brainglobe.info/documentation/brainreg/user-guide/output-files.html). For the QC files see [Registration and its QC](registration_qc.md#outputs).

## Shared storage

When `--shared_base` / `--shared_outdir` is set (at EPFL: `/work/<group>/<last folder of outdir>/`):

```
<shared outdir>/MS181/
├── ch1.ome.zarr                # 6-level OME-Zarr pyramid of the signal channel
├── ch0.ome.zarr                # background channel, only with cellfinder
├── registration_qc/            # as in the results folder
└── detection/<version>/        # detections + atlas points, as in the results folder
```

With a local `--outdir` and no shared storage set, these go into `<outdir>/MS181/` directly.

## Launch directory

```
reports/pipeline_trace.txt                 # every task: status, duration, work directory
reports/pipeline_failures_<run name>.txt   # end-of-run summary (also mailed to notify_email)
.nextflow.log                              # full Nextflow log of the last run
work/                                      # task directories (with -profile local)
```

Set the reports folder with `--report_dir`.
