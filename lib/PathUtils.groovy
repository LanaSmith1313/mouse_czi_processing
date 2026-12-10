class PathUtils {
    /**
     * Extracts filename from path (local or SSH) and removes extension
     * Examples:
     *   "/path/to/file.czi" -> "file"
     *   "user@host:/path/to/file.czi" -> "file"
     */
    static String extractBasename(String pathStr) {
        def filename = pathStr.split('/')[-1]
        return stripExtension(filename)
    }

    /**
     * Removes the file extension; .ome.tif / .ome.tiff count as one extension
     *   "brain.czi" -> "brain", "brain.ome.tiff" -> "brain"
     */
    static String stripExtension(String filename) {
        if (filename ==~ /(?i).+\.ome\.tiff?$/) {
            return filename.replaceAll(/(?i)\.ome\.tiff?$/, '')
        }
        return filename.replaceAll(/\.[^.]+$/, '')
    }

    /**
     * Input format: 'czi' (BIOP CZI loader) or 'bioformats' (BigStitcher's Bio-Formats loader,
     * for .lif, .nd2, .ims, .ome.tiff, .vsi, ...). From the extension unless override is set.
     */
    static String inputFormat(String pathStr, Object override) {
        def forced = override?.toString()?.trim()?.toLowerCase()
        if (forced && forced != 'null' && forced != 'auto') {
            if (!(forced in ['czi', 'bioformats'])) {
                throw new IllegalArgumentException("--input_format must be czi, bioformats or auto, got '${forced}'")
            }
            return forced
        }
        return pathStr.toLowerCase().endsWith('.czi') ? 'czi' : 'bioformats'
    }

    /**
     * Extracts canonical key for matching across processing stages
     * Removes extension AND all processing suffixes (including channel suffixes)
     * Examples:
     *   "file_bigstitcher_aligned_tile.xml" -> "file"
     *   "/path/to/file_icp_refined_asr_C0.tiff" -> "file"
     *   "/path/to/file_C1.tiff" -> "file"
     */
    static String getBaseKey(String pathStr) {
        def basename = extractBasename(pathStr)
        // Only strip suffixes at the END of the name, so a brain ID that happens
        // to contain e.g. "_tile" or "_C2" isn't mangled into another brain's key
        return basename.replaceAll(/(?:_(?:bigstitcher|aligned|tile|icp_refined|asr|C\d+))+$/, '')
    }

    /**
     * True for remote "user@host:/path" inputs, false for local paths
     */
    static boolean isSshPath(String pathStr) {
        return pathStr.contains('@') && pathStr.contains(':')
    }

    /**
     * Splits an input path into its parts. Works for "user@host:/remote/path/to/file.czi"
     * and for a local "/path/to/file.czi" (sshHost is then null).
     * Returns: [sshHost: "user@host", remotePath: "/remote/path/to/file.czi",
     *           remoteDir: "/remote/path/to", basename: "file"]
     */
    static Map parseSshPath(String sshPath) {
        def host = null
        def remotePath = sshPath
        if (isSshPath(sshPath)) {
            def idx = sshPath.indexOf(':')
            host = sshPath.substring(0, idx)
            remotePath = sshPath.substring(idx + 1)
        }
        def remoteDir = remotePath.contains('/') ? remotePath.substring(0, remotePath.lastIndexOf('/')) : '.'
        def basename = stripExtension(remotePath.split('/')[-1])

        return [
            sshHost: host,
            remotePath: remotePath,
            remoteDir: remoteDir,
            basename: basename
        ]
    }

    /**
     * Splits an output folder (no file extension) into host and path.
     *   "user@host:/mnt/lsens-analysis/Lana_Smith/MS181" -> [sshHost: "user@host", remotePath: "/mnt/.../MS181"]
     *   "/data/results/MS181"                            -> [sshHost: null,        remotePath: "/data/results/MS181"]
     */
    static Map parseOutputPath(String outputPath) {
        def info = parseSshPath(outputPath)
        return [sshHost: info.sshHost, remotePath: info.remotePath]
    }

    /**
     * rsync / scp style target: "host:path" for a remote folder, "path" for a local one
     */
    static String target(Object host, String path) {
        return host ? "${host}:${path}" : path
    }

    /**
     * --outdir without trailing slashes; a local relative path is made absolute
     * against the launch directory, so publish tasks (which run in their work
     * directory) write to the right place.
     */
    static String outdir(Map params, Object launchDir) {
        def out = params.outdir?.toString()?.trim()
        if (!out) return null
        out = out.replaceAll('/+$', '')
        if (!isSshPath(out) && !out.startsWith('/')) {
            out = "${launchDir}/${out}".toString()
        }
        return out
    }

    /**
     * Folder on storage the compute and GPU nodes can read and write (OME-Zarr,
     * registration_qc, detections). --shared_outdir, else <shared_base>/<last
     * component of outdir>, else outdir itself when outdir is local. Null when
     * none of those apply (remote outdir and no shared storage configured).
     */
    static String sharedOutdir(Map params, Object launchDir) {
        if (params.shared_outdir) {
            def s = params.shared_outdir.toString().replaceAll('/+$', '')
            return s.startsWith('/') ? s : "${launchDir}/${s}".toString()
        }
        def out = outdir(params, launchDir)
        if (!out) return null
        if (params.shared_base) {
            def name = parseOutputPath(out).remotePath.split('/')[-1]
            return "${params.shared_base.toString().replaceAll('/+$', '')}/${name}".toString()
        }
        return isSshPath(out) ? null : out
    }
}
