#!/usr/bin/env nextflow

/*
 * Spotiflow spot detection on the Kuma GPU cluster (h100), orchestrated from the Jed-side run.
 *
 * Nextflow's slurm executor can only talk to Jed's scheduler, so this process submits an sbatch
 * job to Kuma over SSH and blocks until it finishes (bin/remote_sbatch.sh). Input and output live
 * on /work, which is shared between Jed and Kuma, so no data is copied across clusters.
 *
 * Requirements:
 *   - passwordless SSH Jed -> ${params.kuma_host}
 *   - /work shared between clusters
 *   - model + sbatch script on the shared /home or /work, spotiflow env on /work
 *
 * Output in out_dir: ch<signal>.csv (z,y,x) and detection_run.json (how it was made).
 */
process spotiflowDetectKuma {
    tag "spotiflow ${brain_key} (kuma)"

    input:
    tuple val(brain_key), val(zarr_path), val(out_dir)

    output:
    tuple val(brain_key), val('spotiflow'), val(params.spotiflow_version), val(out_dir), emit: detections

    script:
    def model = "${params.models_dir}/${params.spotiflow_model}"
    def csv = "${out_dir}/${file(zarr_path).name.replaceAll(/\.ome\.zarr$/, '')}.csv"
    """
    bash ${projectDir}/bin/remote_sbatch.sh \\
        -H '${params.kuma_host}' \\
        -s '${params.spotiflow_sbatch}' \\
        -m '${out_dir}' \\
        -e 'SPOTIFLOW_ENV=${params.spotiflow_env ?: "${params.env_cache_dir}/spotiflow_12"}' \\
        -e 'DETECTION_INFO_PY=${projectDir}/bin/detection_info.py' \\
        -e 'DETECTION_RUN_JSON=${out_dir}/detection_run.json' \\
        -e 'DETECTION_MODEL=${model}' \\
        -e 'DETECTION_CSV=${csv}' \\
        -- '${zarr_path}' --verbose --out-dir '${out_dir}' -md '${model}' ${params.spotiflow_args}
    echo "spotiflow predictions written to ${out_dir}"
    """
}
