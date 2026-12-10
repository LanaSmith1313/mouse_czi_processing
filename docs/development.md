# Development

[← README](../README.md)

## Repository layout

```
mouse_czi_processing/
├── main.nf                 # workflow: input resolution, channel wiring, dry run, run summary
├── nextflow.config         # manifest, includes, profiles
├── conf/                   # parameters by topic, profiles, user.config.example
├── modules/
│   ├── fiji.nf             # Fiji install / cache
│   ├── upload_data.nf      # staging inputs, publishing results (bin/publish_to.sh)
│   ├── bigstitcher.nf      # dataset creation, alignment, ICP, ASR, fusion, voxel sizes, XML publishing
│   ├── brainreg.nf         # brainreg env, atlas download, channel organisation, registration
│   ├── ome_zarr.nf         # OME-Zarr env, conversion, publishing
│   ├── registration_qc.nf  # best-registration choice, best_registration/, points-to-atlas
│   ├── spotiflow.nf        # Spotiflow GPU job
│   ├── cellfinder.nf       # cellfinder GPU job
│   └── pipeline_info.nf    # params.json + software_versions.txt
├── bin/                    # Fiji macros (.ijm), Groovy scripts, Python helpers, batch scripts,
│                           # requirements/ (exact Python package versions; bin/ is visible inside containers)
├── lib/PathUtils.groovy    # brain keys, local/remote path handling, outdir resolution
├── assets/                 # placeholder input file
└── docs/
```

Files in `bin/` are on the `PATH` of every task.

## Conventions

- **Brain key.** Every channel item carries the brain key (the input file name without extension and without processing suffixes, `PathUtils.getBaseKey`), and channels are joined on it. Keep it first in new tuples.
- **Local or remote.** A path is remote when it has the form `user@host:/path` (`PathUtils.isSshPath`). Publish with `publish_to.sh <dest> <files…>`, which handles both.
- **Cache keys.** Pass a process only the parameters it uses (see `brainregRunRegistration`). Passing all of `params` makes every unrelated change re-run it on `-resume`.
- **Strict syntax.** The pipeline targets Nextflow ≥ 26.04 strict syntax: no `return` in workflow bodies (use guards), `onComplete:` sections, `env('…')` in configs.

## Testing

```bash
# configs parse, for every profile
for p in epfl slurm local local,test; do nextflow config -profile $p > /dev/null && echo "$p ok"; done

# path resolution without running anything
nextflow run main.nf -profile local --input /tmp/a.czi --outdir results --dry_run

# end to end on the demo dataset (see running_locally.md)
nextflow run main.nf -profile local,test
```

## Python environments

The brainreg, OME-Zarr and registration-QC environments are installed with `pip install --no-deps -r bin/requirements/<env>.txt`, so every package version is fixed. To upgrade one, change the file, delete the cached environment (`<env_cache_dir>/<env>`) and run the demo dataset.

## Adding a detector

1. Add a module like [`modules/cellfinder.nf`](../modules/cellfinder.nf): it submits the GPU job with `bin/remote_sbatch.sh` and emits `(key, detector, version, det_dir)`.
2. Add its name to `detectorList()` and its version to `detectorVersion()` in `main.nf`, and wire it next to the existing detectors.
3. It must write `ch<signal>.csv` (z,y,x, full-resolution voxels) and, ideally, a `detection_run.json` (see [`bin/detection_info.py`](../bin/detection_info.py)). Points-to-atlas then works unchanged.
4. Add its parameters to [`conf/detection.config`](../conf/detection.config) and document them in [Detection](detection.md).

## Releasing

1. Update `manifest.version` in `nextflow.config`, `version` in `CITATION.cff` and `CHANGELOG.md`.
2. Run the demo dataset end to end.
3. Tag: `git tag -a v<version> -m "<version>" && git push --tags`.
