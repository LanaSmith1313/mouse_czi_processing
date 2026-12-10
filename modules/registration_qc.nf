#!/usr/bin/env nextflow

/*
 * Registration selection and points-to-atlas.
 *
 * After the brainreg parameter sweep, every variant of a brain is scored in
 * brain space (bin/registration_scoring.py), the best one is chosen and given a
 * verdict, and two QC figures are drawn (bin/registration_select.py). The
 * spotiflow detections are then pushed into atlas space through the chosen
 * registration (bin/points_to_atlas.py) - always, whatever the verdict; the
 * verdict travels with the points in registration_choice.json / detection_info.json.
 * recordBestRegistration gathers the chosen run for <brain>/best_registration/.
 */

process regQcEnvInstall {
    container params.python_container
    cache 'lenient'
    storeDir params.env_cache_dir

    output:
    path "regqc_env"

    script:
    """
    python3 -m ensurepip --upgrade
    # Exact versions of every package (bin/requirements/regqc_env.txt), so a fresh install
    # matches the environment the pipeline was validated with
    python3 -m pip install --no-deps --target regqc_env -r ${projectDir}/bin/requirements/regqc_env.txt
    echo "Installation complete"
    """
}

process selectBestRegistration {
    container params.python_container
    tag "select registration ${key}"
    // registration_qc/ also goes to the shared folder (next to the OME-Zarr and detections),
    // unless that folder is --outdir itself (it is published to <brain>/registration/ there)
    publishDir path: { "${PathUtils.sharedOutdir(params, workflow.launchDir)}/${key}" },
               mode: 'copy',
               enabled: PathUtils.sharedOutdir(params, workflow.launchDir) != null &&
                        PathUtils.sharedOutdir(params, workflow.launchDir) != PathUtils.outdir(params, workflow.launchDir)

    input:
    path regqc_env
    path atlas_cache
    tuple val(key), val(variant_names), path(variant_dirs, stageAs: 'variant_??')

    output:
    tuple val(key), env('SELECTED'), path("registration_qc/evaluation.json"), emit: selected
    tuple val(key), path("registration_qc"), emit: qc

    script:
    def dirs = variant_dirs instanceof List ? variant_dirs : [variant_dirs]
    def variant_args = [variant_names, dirs].transpose()
        .collect { name, dir -> "--variant '${name}=${dir}'" }.join(' ')
    def qc = params.registration_qc
    """
    export PYTHONPATH=\${PWD}/${regqc_env}:\${PYTHONPATH:-}
    export HOME=\${PWD} MPLCONFIGDIR=\${PWD}/.mpl OPENBLAS_NUM_THREADS=1

    ATLAS_DIR=\$(ls -d ${atlas_cache}/${params.brainreg.atlas}_v* | sort -V | tail -1)
    echo "Atlas: \${ATLAS_DIR}"

    python3 ${projectDir}/bin/registration_select.py \\
        --brain ${key} \\
        --atlas-dir "\${ATLAS_DIR}" \\
        ${variant_args} \\
        --out registration_qc \\
        --display-channel ${qc.display_channel} \\
        --tau ${qc.tau} \\
        --prior-median ${qc.prior_median} \\
        --prior-mad ${qc.prior_mad} \\
        --catastrophic-dice ${qc.catastrophic_dice} \\
        --flat-spread ${qc.flat_spread} \\
        --distortion-prior-median ${qc.distortion_prior_median} \\
        --mask-clip-max ${qc.mask_clip_max}

    SELECTED=\$(cat registration_qc/selected.txt)
    """
}

/*
 * The chosen run's files (symlinked; the publish rsync -L copies them), its QC figure and
 * registration_choice.json, ready to publish as <brain>/best_registration/.
 */
process recordBestRegistration {
    container params.python_container
    tag "record best registration ${key}"

    input:
    tuple val(key), val(variant_name), path(registration, stageAs: 'selected_registration'),
          path(qc_dir, stageAs: 'registration_qc'), val(published_root)

    output:
    tuple val(key), path("best_registration/*"), emit: files
    tuple val(key), path("best_registration/registration_choice.json"), emit: record

    script:
    def root_arg = published_root ? "--published-root '${published_root}'" : ''
    """
    mkdir best_registration
    for f in ${registration}/*; do ln -s "\$(readlink -f "\$f")" best_registration/; done
    for f in ${qc_dir}/*_registration_best.png; do
        if [ -e "\$f" ]; then ln -s "\$(readlink -f "\$f")" best_registration/; fi
    done

    python3 ${projectDir}/bin/registration_record.py \\
        --brain ${key} \\
        --registration ${registration} \\
        --qc ${qc_dir} \\
        --out best_registration/registration_choice.json \\
        ${root_arg} \\
        --run-name '${workflow.runName}' \\
        --nextflow-version '${nextflow.version}' \\
        --pipeline-dir '${projectDir}'
    """
}

process transformPointsToAtlas {
    container params.python_container
    tag "points to atlas ${key} ${detector_version}"
    publishDir path: { "${det_dir}" }, mode: 'copy', saveAs: { fn -> fn.tokenize('/')[-1] }

    input:
    path brainreg_env
    path atlas_cache
    tuple val(key), val(variant_name), path(registration, stageAs: 'selected_registration'),
          path(evaluation_json), path(registration_record, stageAs: 'registration_choice_in.json'),
          val(detector), val(detector_version), path(detections_csv),
          path(detection_run, stageAs: 'detection_run_in.json'),
          path(zarr_meta, stageAs: 'zarr_level0.json'), val(det_dir)

    output:
    tuple val(key), val(detector_version), val(det_dir), path("points/*"), emit: points

    script:
    """
    export PYTHONPATH=\${PWD}/${brainreg_env}:\${PYTHONPATH:-}
    # Own brainglobe config pointing at the cache where it really is (see brainregRunRegistration)
    mkdir -p bg_config
    printf '[default_dirs]\\nbrainglobe_dir = %s\\ninterm_download_dir = %s\\n' "\$(readlink -f ${atlas_cache})" "\${PWD}" > bg_config/bg_config.conf
    export BRAINGLOBE_CONFIG_DIR=\${PWD}/bg_config
    export HOME=\${PWD} OPENBLAS_NUM_THREADS=1

    python3 -u ${projectDir}/bin/points_to_atlas.py \\
        --detections ${detections_csv} \\
        --registration ${registration} \\
        --registration-name '${variant_name}' \\
        --zarr ${zarr_meta} \\
        --evaluation ${evaluation_json} \\
        --registration-record ${registration_record} \\
        --detection-run ${detection_run} \\
        --detector '${detector}' \\
        --detector-version '${detector_version}' \\
        --brain '${key}' \\
        --out points
    """
}

/*
 * Copies files or folders into <output_path>/<subdir>/ (remote or local). Included
 * three times in main.nf: for registration_qc/, best_registration/ and the detections.
 */
process publishFilesToSource {
    tag "publish ${subdir} for ${key}"

    input:
    tuple val(key), path(items), val(output_path), val(subdir)

    script:
    """
    publish_to.sh '${output_path}/${subdir}' ${items}
    """
}
