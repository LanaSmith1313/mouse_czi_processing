# mouse_czi_processing

A [Nextflow](https://www.nextflow.io/) pipeline that turns raw tiled light-sheet acquisitions of whole mouse brains into:

- stitched, fused volumes, one TIFF per channel ([BigStitcher](https://imagej.net/plugins/bigstitcher/))
- an atlas registration chosen automatically from a parameter sweep ([brainreg](https://brainglobe.info/), BrainGlobe atlases)
- cell detections ([Spotiflow](https://github.com/weigertlab/spotiflow) and/or [cellfinder](https://brainglobe.info/)) mapped into atlas space

```
raw file ──► BigStitcher (align channels, tiles, ICP) ──► fused TIFF per channel ──► brainreg sweep ──► best registration
                                                              │                                              │
                                                              └──► OME-Zarr ──► cell detection (GPU) ──► cells in atlas space
```

It runs on a Slurm cluster (built at EPFL on SCITAS Jed, with the GPU steps on Kuma) or on a single Linux workstation.

## Inputs

One file per brain, containing every tile and channel with the tile positions in its metadata:

| Format | Loader |
|---|---|
| Zeiss `.czi` | BIOP's CZI reader (fast) |
| `.lif`, `.nd2`, `.ims`, `.ome.tiff`, `.vsi`, … (anything Bio-Formats opens as one file) | BigStitcher's Bio-Formats loader |

Files can be local (`/data/raw/brain1.czi`) or on a server you reach by SSH (`user@server:/data/raw/brain1.czi`). Already-stitched volumes and folders of separate tile files are not supported. See [Your own data](docs/your_own_data.md).

## Outputs

Everything goes into `--outdir` (local or `user@server:/path`), one folder per brain:

```
<outdir>/
├── <brain>/
│   ├── <brain>_unregistered.xml, <brain>_registered.xml   # BigStitcher datasets before/after stitching
│   ├── ch0/, ch1/, …                                      # fused volume, one TIFF per channel
│   ├── registration/                                      # every run of the brainreg sweep + registration_qc/
│   ├── best_registration/                                 # the chosen run + registration_choice.json
│   └── detection/<detector version>/                      # cells (voxel + atlas space) + provenance JSONs
└── pipeline_info/<run name>/                              # parameters and software versions of each run
```

OME-Zarr pyramids (and, on a cluster, the detections) are written to shared storage that the compute and GPU nodes can reach. Every file is described in [Outputs](docs/outputs.md).

## Installation

Requirements: Linux x86-64, Java 17+, [Nextflow ≥ 26.04](https://www.nextflow.io/docs/latest/install.html), [Apptainer](https://apptainer.org/), `git`, `rsync`, `wget`, `unzip`. For full brains: a node with ~480 GB RAM (see [Pipeline steps](docs/pipeline_steps.md#resources-and-run-times)).

```bash
git clone https://github.com/LanaSmith1313/mouse_czi_processing.git
cd mouse_czi_processing
nextflow -version      # 26.04 or newer
```

You install nothing else by hand: Fiji (with BigStitcher and the BIOP readers), the Python environments and the atlas are installed on the first run and cached. The only exception is the GPU detection environments ([Detection](docs/detection.md#setup)).

## Quick start

**Demo dataset on one machine** (checks an installation, ~4.5 GB download):

```bash
mkdir -p test_data
wget -O test_data/Small.czi "https://zenodo.org/records/8305531/files/Demo%20LISH%204x8%2015pct%20647.czi?download=1"
nextflow run main.nf -profile local,test          # results in ./results/
```

**Your own file on a workstation:**

```bash
nextflow run main.nf -profile local --input /data/raw/brain1.czi --outdir /data/results
```

**LSENS lab members on Jed** (after the [one-time setup](docs/running_on_epfl.md)):

```bash
nextflow run main.nf -resume -profile epfl -c user.config --brain_id MS181,MS182
```

Before a long run, check the paths with `--dry_run` and the voxel sizes with `--check_voxels`.

## Documentation

| Page | Read it for |
|---|---|
| [Pipeline steps](docs/pipeline_steps.md) | What each stage does, skip flags, resources and run times |
| [Configuration](docs/configuration.md) | Every parameter and config file, profiles |
| [Your own data](docs/your_own_data.md) | Bringing data from another microscope or lab: formats, orientation, transfers |
| [Running locally](docs/running_locally.md) | A single workstation, the demo dataset |
| [Running at EPFL](docs/running_on_epfl.md) | One-time setup and daily use on Jed + Kuma with the LSENS NAS |
| [Other clusters](docs/other_clusters.md) | Adapting the pipeline to another site or scheduler |
| [Registration and its QC](docs/registration_qc.md) | The parameter sweep and how the best run is chosen |
| [Detection](docs/detection.md) | Spotiflow and cellfinder, models, GPU setup |
| [Outputs](docs/outputs.md) | Every output file |
| [Troubleshooting](docs/troubleshooting.md) | Failures, resuming, common errors |
| [Development](docs/development.md) | Repository layout, tests, adding a step |

Changes between versions are listed in the [CHANGELOG](CHANGELOG.md).

## Citation

If you use this pipeline, please cite it (see [CITATION.cff](CITATION.cff)) and the tools it is built on: BigStitcher, brainreg / BrainGlobe, Spotiflow and/or cellfinder, and the atlas you register to.

## Credits

Pipeline by **Nicolas Chiaruttini** ([BIOP, EPFL](https://biop.epfl.ch/)), extended by **Lana Smith** (LSENS, EPFL). It combines [BIOP/lightsheet-brain-workflows](https://github.com/BIOP/lightsheet-brain-workflows) with cluster tooling from the LSENS lab. Original project: [NicoKiaru/mouse_czi_processing](https://github.com/NicoKiaru/mouse_czi_processing).

## License

[MIT](LICENSE). The tools the pipeline runs (Fiji and its plugins, brainreg / BrainGlobe, Spotiflow, cellfinder) and the atlases keep their own licenses.
