/*
 * Writes what is needed to reproduce a run into <outdir>/pipeline_info/<run name>/:
 *   params.json            every parameter the run used
 *   software_versions.txt  pipeline version + git commit, Nextflow, container,
 *                          Fiji plugin jars (BigStitcher, BIOP readers, ...) and
 *                          the Python packages of the cached environments
 */
process writePipelineInfo {
    tag 'pipeline_info'
    cache false

    input:
    val fiji_dir
    val params_json
    val output_path

    output:
    path "pipeline_info/*", emit: files

    script:
    def env_names = ['brainreg_env', 'ome_zarr_env', 'regqc_env']
    if (params.detection_runner == 'local') env_names << 'spotiflow_cpu_env'
    def envs = env_names.collect { "${params.env_cache_dir}/${it}" }.join(' ')
    """
    mkdir -p pipeline_info
    cat > pipeline_info/params.json <<'PARAMS_JSON_EOF'
${params_json}
PARAMS_JSON_EOF

    out=pipeline_info/software_versions.txt
    {
        echo "pipeline         : ${workflow.manifest.name ?: 'mouse_czi_processing'} ${workflow.manifest.version}"
        echo "git commit       : \$(git -C '${projectDir}' describe --always --dirty 2>/dev/null || echo unknown)"
        echo "run name         : ${workflow.runName}"
        echo "nextflow         : ${nextflow.version}"
        echo "python container : ${params.python_container}"
        echo "command          : ${workflow.commandLine.replace('"', '\\"').replace('$', '\\$')}"
        echo
        echo "## Fiji plugins (jars)"
        if [ -d '${fiji_dir}/Fiji.app' ]; then
            (cd '${fiji_dir}/Fiji.app' && ls jars plugins 2>/dev/null \\
                | grep -iE 'bigstitcher|multiview|bigdataviewer|spim_data|biop|czi|bio-formats|formats-api|imglib2-[0-9]|imagej-[0-9]|ij-[0-9]' \\
                | sort -u)
        else
            echo "(no Fiji installation found at ${fiji_dir})"
        fi
        for env in ${envs}; do
            echo
            echo "## Python packages: \$(basename \$env)"
            if [ -d "\$env" ]; then
                ls "\$env" | grep '\\.dist-info\$' | sed 's/\\.dist-info\$//' | sort
            else
                echo "(not installed yet)"
            fi
        done
    } > "\$out"

    publish_to.sh '${output_path}/pipeline_info/${workflow.runName}' pipeline_info/params.json "\$out"
    """
}
