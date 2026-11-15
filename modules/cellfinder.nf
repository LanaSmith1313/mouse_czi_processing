#!/usr/bin/env nextflow

/*
 * Cellfinder cell detection (ball-filter candidates + resnet50 classifier) on the Kuma GPU
 * cluster. Same pattern as spotiflowDetectKuma: submitted over SSH by bin/remote_sbatch.sh,
 * reading the signal and background OME-Zarrs on the shared /work.
 *
 * bin/cellfinder_detect.py works block by block and checkpoints, so a job that hits Kuma's time
 * limit is resubmitted (params.cellfinder.resubmits times) and continues where it stopped.
 *
 * Output in out_dir: ch<signal>.csv (z,y,x,p_cell), detection_run.json, cellfinder_blocks.csv.
 */
process cellfinderDetectKuma {
    tag "cellfinder ${brain_key} (kuma)"

    input:
    tuple val(brain_key), val(signal_zarr), val(background_zarr), val(voxel_z), val(voxel_y), val(voxel_x), val(out_dir)

    output:
    tuple val(brain_key), val('cellfinder'), val(params.cellfinder.version), val(out_dir), emit: detections

    script:
    def cf = params.cellfinder
    def d = cf.detection
    def signal_name = file(signal_zarr).name.replaceAll(/\.ome\.zarr$/, '')
    """
    bash ${projectDir}/bin/remote_sbatch.sh \\
        -H '${params.kuma_host}' \\
        -s '${cf.sbatch ?: "${projectDir}/bin/sbatch_cellfinder.batch"}' \\
        -m '${out_dir}' \\
        -r ${cf.resubmits} \\
        -e 'CELLFINDER_ENV=${cf.env ?: "${params.env_cache_dir}/cellfinder"}' \\
        -- '${projectDir}/bin/cellfinder_detect.py' \\
        --signal '${signal_zarr}' \\
        --background '${background_zarr}' \\
        --voxel-sizes ${voxel_z} ${voxel_y} ${voxel_x} \\
        --signal-name '${signal_name}' \\
        --out '${out_dir}' \\
        --model '${cf.model ?: 'default'}' \\
        --threshold ${cf.threshold} \\
        --soma-diameter ${d.soma_diameter} \\
        --ball-xy-size ${d.ball_xy_size} \\
        --ball-z-size ${d.ball_z_size} \\
        --ball-overlap-fraction ${d.ball_overlap_fraction} \\
        --log-sigma-size ${d.log_sigma_size} \\
        --n-sds-above-mean-thresh ${d.n_sds_above_mean_thresh} \\
        --soma-spread-factor ${d.soma_spread_factor} \\
        --max-cluster-size ${d.max_cluster_size} \\
        --batch-size ${cf.batch_size}
    echo "cellfinder detections written to ${out_dir}"
    """
}
