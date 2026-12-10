# Running at EPFL (LSENS lab)

[← README](../README.md)

`-profile epfl` runs the pipeline on the SCITAS **Jed** cluster, sends the GPU detection jobs to **Kuma**, and reads and writes the LSENS NAS through the gateway **haas056**.

## Requirements

| You need | Why |
|---|---|
| A SCITAS account on **Jed** (`standard` and `bigmem` partitions) | Runs the pipeline |
| A SCITAS account on **Kuma** (`h100` partition) | Detection (run with `--skip_detection` without it) |
| SSH access to **`haas056.rcp.epfl.ch`** | Raw data in `/mnt/lsens-data`, results in `/mnt/lsens-analysis` |
| Membership of a Unix group with a folder on **`/work/<group>/`** (default `lsens`) | Shared caches, OME-Zarr and detections |

## One-time setup

All steps run **on the Jed login node** unless stated otherwise.

### 1. Passwordless SSH

The pipeline runs `rsync` and `ssh` without a terminal, so key-based login must work with no prompt.

```bash
ssh-keygen -t ed25519                         # if you have no key yet (Enter at the passphrase prompt)
ssh-copy-id <gaspar>@haas056.rcp.epfl.ch
ssh-copy-id <gaspar>@kuma.hpc.epfl.ch

# both must print the host name without asking anything
ssh -o BatchMode=yes <gaspar>@haas056.rcp.epfl.ch hostname
ssh -o BatchMode=yes <gaspar>@kuma.hpc.epfl.ch hostname
```

### 2. Java and Nextflow

```bash
module load openjdk/21.0.0_35-h27dssk          # also add this line to ~/.bashrc

mkdir -p ~/.local/bin && cd ~/.local/bin
curl -s https://get.nextflow.io | bash
chmod +x nextflow
export PATH="$HOME/.local/bin:$PATH"           # also add this line to ~/.bashrc
nextflow -version                              # 26.04 or newer (upgrade with: nextflow self-update)
```

### 3. Clone and personalise

```bash
cd ~
git clone https://github.com/LanaSmith1313/mouse_czi_processing.git
cd mouse_czi_processing
cp conf/user.config.example user.config        # not tracked by git
```

Fill in `user.config`:

```groovy
params {
    input_host   = '<gaspar>@haas056.rcp.epfl.ch'
    outdir       = '<gaspar>@haas056.rcp.epfl.ch:/mnt/lsens-analysis/<First_Last>'
    kuma_host    = '<gaspar>@kuma.hpc.epfl.ch'
    notify_email = '<you>@epfl.ch'
}
```

If your Unix group is not `lsens`, also set `affiliation = '<group>'` and check that `/work/<group>` exists and is writable (`ls -ld /work/<group>`).

### 4. Detection environments (on Kuma)

See [Detection › Setup](detection.md#setup). Skip this if you run with `--skip_detection`.

### 5. Check the installation

```bash
cd ~/mouse_czi_processing
nextflow run main.nf -profile epfl -c user.config --brain_id MS181 --dry_run          # paths only
nextflow run main.nf -resume -profile epfl -c user.config --brain_id MS181 --check_voxels   # stages one file, installs Fiji
```

The first real run takes longer: Fiji, the Python environments and the atlas are installed into `/work/<group>/` and reused afterwards.

## Running

Nextflow itself keeps running for many hours, so **always start it inside `screen`**:

```bash
screen -S batch1
cd ~/mouse_czi_processing
nextflow run main.nf -resume -profile epfl -c user.config --brain_id MS181,MS182,LS010
```

Detach with `Ctrl+a` then `d`. Reattach with `screen -r batch1` (`screen -ls` lists sessions).

To write a cohort into its own folder, override `--outdir`:

```bash
nextflow run main.nf -resume -profile epfl -c user.config --brain_id MS190,MS191 \
    --outdir <gaspar>@haas056.rcp.epfl.ch:/mnt/lsens-analysis/<First_Last>/cfos_cohort
```

Shared results then go to `/work/<group>/cfos_cohort/` (the last folder name of `--outdir`). Set `--shared_outdir /work/<group>/<First_Last>/cfos_cohort` to keep them under your own name.

## Where things are

**Raw data** (read-only for the pipeline), used by `--brain_id`:

```
haas056:/mnt/lsens-data/<brain_id>/Anatomy/<brain_id>.czi      e.g. MS181/Anatomy/MS181.czi
```

Brain IDs are `<initials><3 digits>` (e.g. `MS181`). The NAS lets you create files but not modify them, which is why results go to a separate tree. Through the GIO mount the share is much slower, so the pipeline always goes over SSH.

**Results** (`--outdir`): `haas056:/mnt/lsens-analysis/<First_Last>/<brain_id>/`, see [Outputs](outputs.md).

**Shared storage on `/work/<group>/`** (seen by Jed and Kuma):

```
/work/<group>/
├── fiji_mouse_czi_processing/   # Fiji install            (automatic)
├── envs/                        # Python envs             (automatic; detector envs: by hand)
├── atlas/                       # BrainGlobe atlases      (automatic)
├── models/                      # Spotiflow models        (by hand)
├── apptainer_cache/             # container images        (automatic)
└── <First_Last>/<brain_id>/     # ch1.ome.zarr, registration_qc/, detection/<version>/
```

**Work directory:** `/scratch/$USER/nf`. Scratch is not backed up and old files are purged, so `-resume` only works for recent runs.

## Pre-staging large files

Copying a CZI from the NAS takes about an hour (more for large brains). If a copy already exists at

```
/scratch/$USER/czi_prestage/<brain_id>.czi
```

the pipeline links it instead of downloading it. You can copy files there in advance, e.g. overnight with `rsync`.

## Monitoring

```bash
squeue -u $USER                                   # Jed jobs
ssh <gaspar>@kuma.hpc.epfl.ch squeue -u <gaspar>  # detection jobs
tail -f .nextflow.log
```

At the end of each run, `reports/pipeline_failures_<run name>.txt` summarises the failures and is mailed to `notify_email`. See [Troubleshooting](troubleshooting.md).
