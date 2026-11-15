process copyResultsToImageFolder {
    tag "${key}_${combo.collect { k, v -> "${k}${v}" }.join('_')}" // Optional: for logging/identification

    input:
    tuple val(key), val(output_path), val(combo), path(output_files), val(original_path)

    // No Output

    script:
    // Construct the target subfolder name from the parameters
    def paramsString = combo.collect { k, v -> "${k}${v}" }.join('_')

    // Use output_path (analysis tree) if available, otherwise fall back to input location
    def targetInfo
    def targetDir
    if (output_path) {
        targetInfo = PathUtils.parseOutputPath(output_path)
        targetDir = "${targetInfo.remotePath}/registration/${key}_${paramsString}"
    } else {
        def sshInfo = PathUtils.parseSshPath(original_path)
        targetInfo = [sshHost: sshInfo.sshHost]
        targetDir = "${sshInfo.remoteDir}/${sshInfo.basename}_${paramsString}"
    }

    """
    echo "Create the target directory via SSH: ${targetInfo.sshHost}:${targetDir}"
    # The destination is a CIFS/SMB share mounted with soft,retrans=1 -- any
    # transient network blip surfaces as EIO/EHOSTDOWN. Retry mkdir and each
    # rsync with backoff so a single blip doesn't fail the whole task.
    for attempt in 1 2 3; do
        if ssh ${targetInfo.sshHost} "mkdir -p ${targetDir}"; then
            break
        fi
        if [ \$attempt -eq 3 ]; then
            echo "ERROR: mkdir failed after 3 attempts"
            exit 1
        fi
        echo "mkdir attempt \$attempt failed; retrying in \$((attempt * 2))s..."
        sleep \$((attempt * 2))
    done

    # Copy each file individually with SMB-friendly flags to remote server
    for file in ${output_files}; do
        success=0
        for attempt in 1 2 3 4 5; do
            if rsync -rltvL --progress --inplace --no-perms --no-owner --no-group --no-times --modify-window=1 "\$file" "${targetInfo.sshHost}:${targetDir}/"; then
                success=1
                break
            fi
            backoff=\$((2 ** attempt))
            echo "rsync of \$file failed on attempt \$attempt; retrying in \${backoff}s..."
            sleep \$backoff
        done
        if [ \$success -ne 1 ]; then
            echo "ERROR: rsync of \$file failed after 5 attempts"
            exit 1
        fi
    done

    echo "Successfully copied results to: ${targetInfo.sshHost}:${targetDir}"
    """
}

process publishFusedChannelsToSource {
    tag "publish fused channels for ${base_name}"

    input:
    tuple val(base_name), path(channel_files), val(output_path)

    script:
    def targetInfo = PathUtils.parseOutputPath(output_path)

    """
    # The destination (${targetInfo.sshHost}:${targetInfo.remotePath}) is a CIFS/SMB
    # share; transient I/O errors (rsync exit 11/23, often AFTER the bytes are across)
    # surface as task failures. Retry mkdir and each rsync with backoff so a single
    # blip doesn't abort the whole run. rsync --inplace makes retries resume cheaply.
    for f in ${channel_files}; do
        # Extract channel number from filename (e.g. _C0.tiff -> 0)
        ch_num=\$(echo "\$f" | grep -oP '_C\\K[0-9]+(?=\\.tiff)')
        if [ -z "\$ch_num" ]; then
            echo "WARNING: Could not extract channel number from \$f, skipping"
            continue
        fi

        target_dir="${targetInfo.remotePath}/ch\${ch_num}"
        echo "Publishing \$f to ${targetInfo.sshHost}:\${target_dir}/"

        for attempt in 1 2 3; do
            if ssh ${targetInfo.sshHost} "mkdir -p \${target_dir}"; then break; fi
            if [ \$attempt -eq 3 ]; then echo "ERROR: mkdir failed after 3 attempts"; exit 1; fi
            echo "mkdir attempt \$attempt failed; retrying in \$((attempt * 2))s..."
            sleep \$((attempt * 2))
        done

        success=0
        for attempt in 1 2 3 4 5; do
            if rsync -rltvL --progress --inplace --no-perms --no-owner --no-group --no-times --modify-window=1 \\
                "\$f" "${targetInfo.sshHost}:\${target_dir}/"; then
                success=1
                break
            fi
            backoff=\$((2 ** attempt))
            echo "rsync of \$f failed on attempt \$attempt; retrying in \${backoff}s..."
            sleep \$backoff
        done
        if [ \$success -ne 1 ]; then
            echo "ERROR: rsync of \$f failed after 5 attempts"
            exit 1
        fi
    done

    echo "Successfully published fused channels to ${targetInfo.sshHost}:${targetInfo.remotePath}/ch*/"
    """
}

process stageFilesRSyncSSH {
    tag "stageRSyncSSH_${ssh_path.split('/')[-1]}"

    // Disable Nextflow's automatic staging
    stageInMode 'copy'
    
    input:
    val(ssh_path)
    
    output:
    path "${ssh_path.split('/')[-1]}", emit: staged_file
    
    script:
    def filename = ssh_path.split('/')[-1]
    """
    # Fast-path: if a pre-staged copy exists in the prestage dir, symlink to it
    # (resolving through any symlink) instead of re-downloading from haas. This
    # lets you pre-position large CZIs on scratch and have resume pick them up.
    PRESTAGE="/scratch/${System.getProperty('user.name')}/czi_prestage/${filename}"
    if [ -e "\$PRESTAGE" ]; then
        echo "Using pre-staged ${filename} from \$PRESTAGE"
        ln -s "\$(readlink -f "\$PRESTAGE")" "./${filename}"
    else
        echo "No pre-staged copy found; downloading ${filename} from haas"
        rsync -avz --progress "${ssh_path}" ./
    fi

    if [ ! -f "${filename}" ]; then
        echo "ERROR: File transfer failed (no ${filename} produced)"
        exit 1
    fi
    """
}