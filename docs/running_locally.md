# Running locally

[← README](../README.md)

The pipeline runs on a single Linux machine with `-profile local`. Every step runs on that machine, and no scheduler or SSH is needed.

## Requirements

- Linux x86-64 (Fiji runs on the host). On Windows, use WSL2. macOS is not supported.
- Java 17+, [Nextflow ≥ 26.04](https://www.nextflow.io/docs/latest/install.html), [Apptainer](https://apptainer.org/docs/admin/main/installation.html) (or Docker, see below), `rsync`, `wget`, `unzip`, `git`
- Disk: the 4.5 GB demo needs about 65 GB free (about 35 GB in `./work/`, 25 GB in `./results/`, most of it the 9 registrations of the sweep). A whole brain needs several times its CZI size. Once the results are checked, `nextflow clean -f` frees the task directories in `./work/` and keeps the cached Fiji, environments and atlas.
- Internet access on the first run (Fiji, Python packages, the container image and the atlas are downloaded and cached under `./work/`; the Spotiflow environment, 1.6 GB, only when you run detection)
- Memory: the demo is set to fit in 32 GB (Fiji gets 16 GB, and two registrations run at a time). A whole brain at full resolution needs several hundred GB: the cluster setup gives 480 GB to alignment and fusion and 150 GB to each brainreg run. With less, raise `--bigstitcher.fusion_config.downsample`.

## Demo dataset

```bash
mkdir -p test_data
wget -O test_data/Small.czi \
  "https://zenodo.org/records/8305531/files/Demo%20LISH%204x8%2015pct%20647.czi?download=1"
nextflow run main.nf -profile local,test
```

Results go to `./results/Small/`. The demo runs every step the local profile can run, Spotiflow detection included (on the CPU, in `ch0`; the model and the Spotiflow environment are downloaded on the first run). To skip detection, add `--detectors ''`.

The demo is a cleared mouse brain from the LSENS lab, imaged on a Zeiss LightSheet Z1: 32 tiles (4 × 8), one channel, 1.87 µm pixels and 100 µm between planes ([Zenodo record](https://zenodo.org/records/8305531)). The planes are far apart (and its orientation may not match the default `IPR`), so expect a poor registration verdict.

> **Note:** the demo dataset is only for checking that the pipeline installs and runs end to end. Its registration and detection results are not representative of what the pipeline gives on real data, so don't use them to judge quality.

## Your own files

```bash
nextflow run main.nf -profile local \
    --input /data/raw/brain1.czi,/data/raw/brain2.czi \
    --outdir /data/results
```

Inputs can also be remote (`user@server:/path/brain1.czi`, copied over SSH), and so can `--outdir`. See [Your own data](your_own_data.md).

What runs locally:

| Step | Local profile |
|---|---|
| Stitching, fusion, registration, QC | yes |
| OME-Zarr | yes, into `--outdir` |
| Detection | off by default. `--detectors spotiflow` runs Spotiflow on this machine's CPU, with the model in `./work/models/` ([Detection › On one machine](detection.md#on-one-machine-no-gpu-cluster)). cellfinder needs the GPU cluster |
| Points-to-atlas | for the detections just made, or for ones you already have (`--detectors spotiflow --skip_detection` reuses `<outdir>/<brain>/detection/<version>/ch1.csv`) |

To limit how much of the machine Nextflow uses, add a config:

```groovy
// workstation.config
executor.cpus   = 32
executor.memory = '500 GB'
process {
    withName: 'alignChannelsWithBigstitcher|alignTilesWithBigstitcher|fuseBigStitcherDataset' { memory = '400 GB' }
    withName: 'brainregRunRegistration' { memory = '150 GB'; cpus = 16 }
}
```

```bash
nextflow run main.nf -profile local -c workstation.config --input ... --outdir ...
```

Nextflow does not start a task that asks for more than `executor.memory`.

## Docker instead of Apptainer

```groovy
apptainer.enabled = false
docker.enabled    = true
```

## Development

Install VS Code with the Nextflow extension for syntax checks. See [Development](development.md).
