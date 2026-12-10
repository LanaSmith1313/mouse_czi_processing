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

/*
 * Downloads the Spotiflow model (a zip of the model folder, spotiflow_model_url) into
 * models_dir, once: only used when <models_dir>/<spotiflow_model> does not exist, so a model
 * already in place (the lab's copy on the cluster) is used as it is. Runs on the host (wget,
 * unzip), like setupFiji; on a cluster its node needs internet access.
 */
process downloadSpotiflowModel {
    tag "${params.spotiflow_model}"
    storeDir params.models_dir

    output:
    path "${params.spotiflow_model}"

    script:
    """
    wget -q -O model.zip '${params.spotiflow_model_url}'
    echo '${params.spotiflow_model_sha256}  model.zip' | sha256sum -c - || {
        echo "ERROR: the model downloaded from ${params.spotiflow_model_url} does not match spotiflow_model_sha256"
        exit 1
    }
    unzip -q model.zip
    rm model.zip
    if [ ! -f '${params.spotiflow_model}/best.pt' ]; then
        echo "ERROR: the zip has no ${params.spotiflow_model}/best.pt (spotiflow_model must name the folder in the zip)"
        exit 1
    fi
    """
}

/*
 * Spotiflow on this machine, on the CPU (--detection_runner local, set by -profile local).
 * Same model, arguments and outputs as spotiflowDetectKuma, so everything after detection
 * (points-to-atlas, publishing) is the same. Much slower than the GPU cluster.
 */
process spotiflowEnvInstall {
    container params.python_container
    cache 'lenient'
    storeDir params.env_cache_dir

    output:
    path "spotiflow_cpu_env"

    script:
    """
    python3 -m ensurepip --upgrade
    # Exact versions (bin/requirements/spotiflow_cpu_env.txt); torch and torchvision are the
    # CPU builds, from the PyTorch index
    python3 -m pip install --no-deps --target spotiflow_cpu_env \\
        --extra-index-url https://download.pytorch.org/whl/cpu \\
        -r ${projectDir}/bin/requirements/spotiflow_cpu_env.txt
    echo "Spotiflow environment installation complete"
    """
}

process spotiflowDetectLocal {
    container params.python_container
    tag "spotiflow ${brain_key} (local)"

    input:
    path spotiflow_env
    // The zarr and the model are staged (symlinked), so the container can read them
    tuple val(brain_key), path(zarr), val(zarr_path), path(model), val(model_path), val(out_dir)

    output:
    tuple val(brain_key), path("detections/*"), val(out_dir), emit: detections

    script:
    def csv = "${zarr.name.replaceAll(/\.ome\.zarr$/, '')}.csv"
    // Limit PyTorch to the task's cpus only when they were set (> 1): every task gets 1 by
    // default, and one thread would make it ~20x slower. Unset, PyTorch uses every core.
    def threads = task.cpus > 1 ? "export OMP_NUM_THREADS=${task.cpus} MKL_NUM_THREADS=${task.cpus}" : ''
    """
    export PYTHONPATH=\${PWD}/${spotiflow_env}:\${PYTHONPATH:-}
    export HOME=\${PWD} MPLCONFIGDIR=\${PWD}/.mpl TORCH_HOME=\${PWD}/.torch
    ${threads}
    mkdir -p detections

    START=\$(date +%s)
    python3 -m spotiflow.cli.predict '${zarr}' --verbose --device cpu \\
        --out-dir detections -md '${model}' ${params.spotiflow_args}

    # Same file name as on the cluster: ch<signal>.csv
    if [ ! -s 'detections/${csv}' ]; then
        found=\$(ls detections/*.csv 2>/dev/null | head -1)
        if [ -z "\$found" ]; then echo "ERROR: spotiflow wrote no csv"; exit 1; fi
        mv "\$found" 'detections/${csv}'
    fi

    python3 ${projectDir}/bin/detection_info.py --out detections/detection_run.json \\
        --detector spotiflow --model '${model}' --input '${zarr_path}' \\
        --detections 'detections/${csv}' --packages spotiflow torch numpy zarr \\
        --start "\${START}" --end "\$(date +%s)" \\
        -- '${zarr_path}' --device cpu -md '${model_path}' ${params.spotiflow_args}
    """
}

/*
 * Copies the local detections to their folder in the shared outdir (out_dir), outside the
 * container, which may not see it. Emits once they are there, like spotiflowDetectKuma.
 */
process publishLocalDetections {
    tag "publish detections ${brain_key}"

    input:
    tuple val(brain_key), path(files), val(out_dir)

    output:
    tuple val(brain_key), val('spotiflow'), val(params.spotiflow_version), val(out_dir), emit: detections

    script:
    """
    mkdir -p '${out_dir}'
    cp -L ${files} '${out_dir}/'
    echo "spotiflow predictions written to ${out_dir}"
    """
}
