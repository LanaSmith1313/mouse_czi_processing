/*
 * Moving data in and out of the pipeline: staging the raw input from a remote
 * server, and publishing results into --outdir. Every publish goes through
 * bin/publish_to.sh, which works for a remote destination (user@host:/path,
 * copied over SSH) and for a local folder alike.
 */

/*
 * Copies one registration run of the sweep into <brain outdir>/registration/<key>_<params>/
 */
process copyResultsToImageFolder {
    tag "${key}_${combo.collect { k, v -> "${k}${v}" }.join('_')}"

    input:
    tuple val(key), val(output_path), val(combo), path(output_files), val(original_path)

    script:
    def paramsString = combo.collect { k, v -> "${k}${v}" }.join('_')
    def target = "${output_path}/registration/${key}_${paramsString}"
    """
    publish_to.sh '${target}' ${output_files}
    """
}

/*
 * Copies each fused channel TIFF (..._C<n>.tiff) into <brain outdir>/ch<n>/
 */
process publishFusedChannelsToSource {
    tag "publish fused channels for ${base_name}"

    input:
    tuple val(base_name), path(channel_files), val(output_path)

    script:
    """
    for f in ${channel_files}; do
        # Channel number from the file name (e.g. _C0.tiff -> 0)
        ch_num=\$(echo "\$f" | grep -oP '_C\\K[0-9]+(?=\\.tiff)')
        if [ -z "\$ch_num" ]; then
            echo "WARNING: Could not extract channel number from \$f, skipping"
            continue
        fi
        publish_to.sh '${output_path}/ch'"\${ch_num}" "\$f" || exit 1
    done
    """
}

/*
 * Copies a remote input (user@host:/path/file) to the task directory. If a copy
 * already exists in --prestage_dir it is linked instead of downloaded again,
 * so large files can be copied in advance.
 */
process stageFilesRSyncSSH {
    tag "stageRSyncSSH_${ssh_path.split('/')[-1]}"

    input:
    val(ssh_path)

    output:
    path "${ssh_path.split('/')[-1]}", emit: staged_file

    script:
    def filename = ssh_path.split('/')[-1]
    def prestage = params.prestage_dir ? "${params.prestage_dir.toString().replaceAll('/+$', '')}/${filename}" : ''
    """
    PRESTAGE="${prestage}"
    if [ -n "\$PRESTAGE" ] && [ -e "\$PRESTAGE" ]; then
        echo "Using pre-staged ${filename} from \$PRESTAGE"
        ln -s "\$(readlink -f "\$PRESTAGE")" "./${filename}"
    else
        echo "Downloading ${ssh_path}"
        rsync -avz --progress "${ssh_path}" ./
    fi

    if [ ! -f "${filename}" ]; then
        echo "ERROR: File transfer failed (no ${filename} produced)"
        exit 1
    fi
    """
}
