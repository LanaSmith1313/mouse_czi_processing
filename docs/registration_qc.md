# Registration and its QC

[← README](../README.md)

## The sweep

Each brain is registered to a BrainGlobe atlas (`brainreg.atlas`, default `perens_lsfm_mouse_20um`, a light-sheet template) with [brainreg](https://brainglobe.info/documentation/brainreg/) (NiftyReg backend). The channel `brainreg.channel_used_for_registration` (default 0, autofluorescence) is registered, and the other channels are transformed with it.

No single set of freeform parameters suits every brain, so brainreg runs once for every combination of the sweep parameters:

| Parameter | Default |
|---|---|
| `bending_energy_weight` | `[0.7, 0.8, 0.9]` |
| `grid_spacing` | `[-20, -30, -40]` |
| `smoothing_sigma_floating` | `['-1']` |

That is 9 runs per brain. Every run is published to `<outdir>/<brain>/registration/<brain>_atlas<atlas>_bending_energy_weight<x>_grid_spacing<y>_smoothing_sigma_floating<z>/`. For a single run, give one value per list (in a `-c` config).

## Choosing the best run

All runs of a brain are scored in **brain space** ([`bin/registration_scoring.py`](../bin/registration_scoring.py)). The downsampled registration channel is the same in every run, so a tissue mask is computed once per brain. Each run's warped atlas annotation is then compared with that mask:

| Score | Use |
|---|---|
| `dice`: volume-matched Dice between tissue mask and warped annotation | selection objective |
| `distortion_sd`: spread of per-structure log volume ratios against the atlas, after removing global scale | regularity guard |
| `assd_um`, `hd95_um`, `edge_ratio` | reported for diagnosis only |

The choice ([`bin/registration_select.py`](../bin/registration_select.py)):

1. Runs whose `distortion_sd` is more than 2 × `distortion_prior_median` are rejected: those warps have distorted the atlas rather than fitted it.
2. Among the rest, the highest Dice wins. Runs within `tau` (0.005) of the best are treated as tied, because the metric cannot order differences that small, and the **smoothest** of the tied runs is chosen.

## Verdict

The best Dice is compared with quality levels from a reference cohort of 21 brains (`prior_median` = 0.974, `prior_mad` = 0.0055):

| Verdict | Quality | Condition |
|---|---|---|
| good | GOOD | Dice ≥ median − 2 MAD (acceptable level) |
| good (borderline) | CHECK | within one MAD of the acceptable level |
| mediocre | CHECK | between the acceptable and the failed level (median − 3 MAD) |
| failed | BAD | below the failed level |
| catastrophic | BAD | Dice < `catastrophic_dice` (0.90), whatever the cohort |
| check mask | CHECK | the tissue mask itself looks wrong (`mask_clip_max`, volume ratio), so the scores can't be trusted |

The verdict comes with an explanation and a suggested next step. A uniformly low sweep ("flat", spread < `flat_spread`) points at the input: orientation, brain geometry, voxel sizes. A sweep with a large spread points at the freeform parameters.

The pipeline always publishes the chosen run and maps the detections through it, **whatever the verdict**. The verdict travels with the results (`registration_choice.json`, `detection_info.json`), so check it before using a brain.

**With other data or another atlas**, the priors do not apply as-is. Run a few brains, check them by eye, and set `prior_median` / `prior_mad` from the Dice values of the ones you accept.

## Outputs

```
<brain>/registration/registration_qc/
├── scores.csv                          # one row per run; `selected` marks the winner
├── evaluation.json                     # verdict, quality, explanation, suggested next step
├── selected.txt                        # name of the chosen run
├── <brain>_registration_variants.png   # every run on the same slices, winner framed
└── <brain>_registration_best.png       # chosen run over coronal slices + two other planes

<brain>/best_registration/
├── (every file of the chosen brainreg run: registered_atlas.tiff, deformation_field_*.tiff, volumes.csv, brainreg.json, …)
├── <brain>_registration_best.png
└── registration_choice.json            # which run, why, the scores of all runs, pipeline version
```

`--skip_registration_selection` turns this off (and with it `best_registration/` and points-to-atlas).
