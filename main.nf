#!/usr/bin/env nextflow
include { setupFiji } from './modules/fiji'

include { copyResultsToImageFolder; stageFilesRSyncSSH; publishFusedChannelsToSource } from './modules/upload_data'

include {
    makeCziDatasetForBigstitcher;
    makeBioformatsDatasetForBigstitcher;
    alignChannelsWithBigstitcher;
    alignTilesWithBigstitcher;
    icpRefinementWithBigstitcher;
    reorientToASRWithBigstitcher;
    fuseBigStitcherDataset;
    getVoxelSizes;
    getVoxelSizes as getOriginalVoxelSizes;
    publishInitialXmlToSource;
    publishStitchedXmlToSource; } from './modules/bigstitcher'

include { brainregEnvInstall;
          brainregRunRegistration;
          downloadAtlas;
          organizeChannelsForBrainreg } from './modules/brainreg'

include { omeZarrEnvInstall; convertTiffToOmeZarr; publishOmeZarr; stageFusedCh1 } from './modules/ome_zarr'
include { spotiflowDetectKuma; downloadSpotiflowModel; spotiflowEnvInstall; spotiflowDetectLocal; publishLocalDetections } from './modules/spotiflow'
include { cellfinderDetectKuma } from './modules/cellfinder'
include { writePipelineInfo } from './modules/pipeline_info'
include { regQcEnvInstall;
          selectBestRegistration;
          recordBestRegistration;
          transformPointsToAtlas;
          publishFilesToSource as publishRegistrationQcToSource;
          publishFilesToSource as publishBestRegistrationToSource;
          publishFilesToSource as publishDetectionsToSource } from './modules/registration_qc'

// Helper function to ensure parameter is a list
def ensureList(param) {
    return param instanceof List ? param : [param]
}

// --outdir (absolute; user@host:/path or a local path), null if not set
def outdir() {
    return PathUtils.outdir(params, workflow.launchDir)
}

// Folder the compute and GPU nodes share (OME-Zarr, registration_qc, detections), see
// PathUtils.sharedOutdir. Null when --outdir is remote and no shared storage is configured.
def sharedOutdir() {
    return PathUtils.sharedOutdir(params, workflow.launchDir)
}

// Results folder of one brain: <outdir>/<key> (remote or local)
def brainOutputDir(key) {
    return "${outdir()}/${key}"
}

// Folder of one brain on the shared storage (OME-Zarrs, registration_qc/, detection/)
def workBrainDir(key) {
    return "${sharedOutdir()}/${key}"
}

// Parameters replaced in 1.0.0: stop with a message that says what to use instead
def checkRetiredParams() {
    def retired = [
        user_name           : '--outdir <host>:<output_base_path>/<user_name> (the full output folder)',
        analysis_subfolder  : '--outdir <host>:<output_base_path>/<user_name>/<analysis_subfolder>',
        output_base_path    : '--outdir (the full output folder)',
        ssh_host            : '--input_host (server holding the raw data, used with --brain_id)',
        ome_zarr_output_base: '--shared_base (or --shared_outdir)',
    ]
    def used = retired.findAll { name, repl -> params[name] != null }
    if (used) {
        def msg = used.collect { name, repl -> "  --${name} was replaced by ${repl}" }.join('\n')
        error "Parameters renamed in version 1.0.0:\n${msg}\n" +
              "Example (lab members): -profile epfl --brain_id MS181 --outdir <gaspar>@haas056.rcp.epfl.ch:/mnt/lsens-analysis/First_Last\n" +
              "See docs/troubleshooting.md (Updating from a version before 1.0.0)."
    }
}

// OME-Zarr of fused channel `ch` of a brain on /work
def zarrPath(key, ch) {
    return "${workBrainDir(key)}/ch${ch}.ome.zarr"
}

// Detectors selected with --detectors (spotiflow, cellfinder)
def detectorList() {
    def known = ['spotiflow', 'cellfinder']
    def list = params.detectors ? params.detectors.toString().split(',').collect { d -> d.trim().toLowerCase() }.findAll { d -> d } : []
    def unknown = list.findAll { d -> !(d in known) }
    if (unknown) {
        throw new IllegalArgumentException("Unknown detector(s) ${unknown} in --detectors (known: ${known.join(', ')})")
    }
    return list.unique()
}

// Output folder name of a detector: <brain>/detection/<version>
def detectorVersion(detector) {
    return detector == 'cellfinder' ? params.cellfinder.version : params.spotiflow_version
}

// Is this detector run in this execution (otherwise existing detections are reused)?
def runsDetector(detector) {
    if (params.skip_detection) return false
    return detector == 'cellfinder' ? !params.skip_cellfinder : !params.skip_spotiflow
}

// Detections of a brain on /work: <user>/<brain>/detection/<version>/
def detectionDir(key, version) {
    return "${workBrainDir(key)}/detection/${version}"
}

// Folder of existing detections: the current layout, or the layout used before Nov 2026
// (<user>/detection_results/<version>/<brain>/) for brains detected earlier
def existingDetectionDir(key, version) {
    def csv = "ch${params.detection_signal_channel}.csv"
    def current = detectionDir(key, version)
    def legacy = "${sharedOutdir()}/detection_results/${version}/${key}"
    if (file("${current}/${csv}").exists() || !file("${legacy}/${csv}").exists()) {
        return current
    }
    return legacy
}

// Registration folder name, as copyResultsToImageFolder publishes it
def variantName(key, combo) {
    return "${key}_" + combo.collect { k, v -> "${k}${v}" }.join('_')
}

// Map orientation letter to anatomical axis pair
def letterToAxis(letter) {
    def axisMap = ['A': 'AP', 'P': 'AP', 'S': 'SI', 'I': 'SI', 'R': 'RL', 'L': 'RL']
    def axis = axisMap[letter.toUpperCase()]
    if (axis == null) {
        throw new IllegalArgumentException("Unknown orientation letter: ${letter}")
    }
    return axis
}

// Permute voxel sizes from any orientation to ASR
// Orientation convention: 1st letter = Z, 2nd = Y, 3rd = X
// ASR target: Z=A(AP), Y=S(SI), X=R(RL)
def permuteVoxelsToASR(String orientation, double vx, double vy, double vz) {
    def orig = orientation.toUpperCase()
    // Original axes: which anatomical axis is on each image axis
    def orig_x_axis = letterToAxis(orig[2])  // 3rd letter = X
    def orig_y_axis = letterToAxis(orig[1])  // 2nd letter = Y
    def orig_z_axis = letterToAxis(orig[0])  // 1st letter = Z

    def orig_axes = [orig_x_axis, orig_y_axis, orig_z_axis]
    def orig_voxels = [vx, vy, vz]

    // ASR target: X=RL, Y=SI, Z=AP
    def target_axes = ['RL', 'SI', 'AP']

    def new_voxels = target_axes.collect { target_ax ->
        def idx = orig_axes.indexOf(target_ax)
        if (idx < 0) throw new IllegalArgumentException(
            "Cannot find axis ${target_ax} in orientation ${orig} (axes: ${orig_axes})")
        orig_voxels[idx]
    }
    return new_voxels  // [new_vx, new_vy, new_vz]
}

workflow {
    main:

    checkRetiredParams()

    // OME-Zarr-only mode (replaces `-entry omeZarrOnly`, which Nextflow >= 26
    // no longer supports): convert already-fused ch1 TIFFs and do nothing else.
    if (params.ome_zarr_only) {
        omeZarrOnly()
    }

    // Resolve input: construct SSH paths from brain_id, or use --input directly
    def resolved_input = params.input
    if (params.brain_id && !params.input) {
        def brain_ids = params.brain_id.split(',').collect { it.trim() }
        if (!params.input_base_path) {
            error "--brain_id needs --input_base_path (and --input_host for a remote server); they are set by -profile epfl. Otherwise use --input <file>[,<file>...]"
        }
        def constructed = brain_ids.collect { id ->
            PathUtils.target(params.input_host, "${params.input_base_path}/${id}/Anatomy/${id}.${params.input_extension}")
        }
        resolved_input = constructed.join(',')
        log.info "Constructed input paths from brain_id: ${resolved_input}"
    }

    // Results go to --outdir: needed for everything but --dry_run and --check_voxels
    if (!outdir() && !params.dry_run && !params.check_voxels) {
        error "Set --outdir: the folder results are written to, e.g. --outdir /data/results or --outdir user@server:/path/results"
    }
    if (outdir() && !sharedOutdir() && !params.dry_run) {
        log.warn "--outdir is on a remote server and no shared storage is set (--shared_base / --shared_outdir): " +
                 "OME-Zarr conversion, detection and points-to-atlas are skipped."
    }

    // Dry run: print resolved paths and do nothing else
    if (params.dry_run && !params.ome_zarr_only) {
        log.info "========================================="
        log.info "  DRY RUN - No processing will be done"
        log.info "========================================="
        if (resolved_input) {
            def dry_run_files = resolved_input.split(',').collect { it.trim() }
            dry_run_files.each { path_str ->
                def key = PathUtils.getBaseKey(path_str)
                log.info ""
                log.info "Brain: ${key}"
                log.info "  Input:  ${path_str} (${PathUtils.inputFormat(path_str, params.input_format)} loader)"
                if (outdir()) {
                    def output_base = brainOutputDir(key)
                    log.info "  Output: ${output_base}/"
                    log.info "    XML:          ${output_base}/${key}_unregistered.xml"
                    log.info "    XML:          ${output_base}/${key}_registered.xml"
                    log.info "    Channels:     ${output_base}/ch0/, ch1/, ..."
                    def detectors = sharedOutdir() ? detectorList() : []
                    if (!params.skip_ome_zarr && sharedOutdir()) {
                        def zarr_channels = [params.detection_signal_channel]
                        if ('cellfinder' in detectors) zarr_channels << params.detection_background_channel
                        zarr_channels.unique().each { ch -> log.info "    OME-Zarr:     ${zarrPath(key, ch)}" }
                    }
                    log.info "    Registration: ${output_base}/registration/${key}_<param_combo>/   (all runs)"
                    if (!params.skip_registration_selection) {
                        log.info "    Reg. QC:      ${output_base}/registration/registration_qc/"
                        if (sharedOutdir() && sharedOutdir() != outdir()) log.info "                  ${workBrainDir(key)}/registration_qc/"
                        log.info "    Best reg.:    ${output_base}/best_registration/   (best run + registration_choice.json + png)"
                    }
                    detectors.each { det ->
                        def version = detectorVersion(det)
                        def work_dir = runsDetector(det) ? detectionDir(key, version) : existingDetectionDir(key, version)
                        log.info "    Detection:    ${det}${runsDetector(det) ? '' : ' (reused, not run)'}"
                        log.info "                  ${work_dir}/"
                        if (!params.skip_registration_selection && !params.skip_points_to_atlas) {
                            if (brainOutputDir(key) != workBrainDir(key)) {
                                log.info "                  ${output_base}/detection/${version}/   (+ atlas points, detection_info.json)"
                            }
                        }
                    }
                } else {
                    log.info "  Output: NOT CONFIGURED (set --outdir)"
                }
            }
        } else {
            log.info "No input specified (use --brain_id or --input)"
        }
        log.info ""
        log.info "========================================="
    }

    // Strict syntax (Nextflow >= 26) forbids `return` in a workflow body, so the
    // early exits (dry run, check voxels, skip flags) are expressed as guards.
    def do_setup = !params.dry_run && !params.ome_zarr_only
    def do_pipeline = do_setup && !params.check_voxels
    def do_registration = do_pipeline && !params.skip_registration
    def do_selection = do_registration && !params.skip_registration_selection
    def do_points = do_selection && !params.skip_points_to_atlas && sharedOutdir() != null

    if (do_setup) {
        // Check if Fiji already exists, otherwise set it up
        if (file("${params.fiji_cache_dir}/fiji_installation").exists()) {
            fiji_path = Channel.value("${params.fiji_cache_dir}/fiji_installation")
            log.info "Using cached Fiji installation at: ${params.fiji_cache_dir}/fiji_installation"
        } else {
            log.info "Setting up new Fiji installation..."
            fiji_path = setupFiji()
        }

        // Versions + parameters of this run -> <outdir>/pipeline_info/<run name>/
        if (outdir() && !params.check_voxels) {
            writePipelineInfo(fiji_path, groovy.json.JsonOutput.prettyPrint(groovy.json.JsonOutput.toJson(params)), outdir())
        }
    
        // Handle input files - properly split comma-separated input
        if (resolved_input) {
            // Split by comma, trim whitespace, and create channel
            input_files = resolved_input.split(',').collect { it.trim() }

            // Separate SSH paths from local paths
            images = Channel.fromList(input_files).map { path_str ->
                if (PathUtils.isSshPath(path_str)) {
                    // This is an SSH path - don't try to convert to file object
                    return path_str
                } else {
                    // This is a local path
                    return file(path_str, checkIfExists: true)
                }
            }

            // Check for duplicate basenames - unique key is required!
            def basenames = input_files.collect {
                def basename = PathUtils.extractBasename(it)
                return basename
            }

            def duplicates = basenames.countBy { it }.findAll { name, n -> n > 1 }.keySet()
            if (duplicates) {
                throw new IllegalArgumentException(
                    "Duplicate basenames found in input files: ${duplicates.join(', ')}. " +
                    "All input files must have unique basenames."
                )
            }

            // Debug: show what files were found BEFORE processing
            images.view { "Found input file: $it" }
        } else {
            log.info "WARNING: no input file defined - running the pipeline will only install tools without using them"
            images = Channel.empty()
        }
    
        // Remote inputs (user@host:/path) are copied to the work directory first;
        // local files are read in place
        def ssh_images = images.filter { it instanceof String }
        def local_images = images.filter { !(it instanceof String) }
        staged_files = stageFilesRSyncSSH(ssh_images).mix(local_images)
    }
    
    // Check voxels mode: extract original voxel sizes from CZI and show fusion preview
    if (do_setup && params.check_voxels) {
        log.info "========================================="
        log.info "  CHECK VOXELS - Voxel size analysis"
        log.info "========================================="
        getOriginalVoxelSizes(staged_files, fiji_path)
        getOriginalVoxelSizes.out.voxel_sizes.view { name, x, y, z ->
            def vx = x as double
            def vy = y as double
            def vz = z as double
            def reorient = params.bigstitcher.reorientation

            // Permute voxels if ASR reorientation is enabled
            def eff_vx = vx
            def eff_vy = vy
            def eff_vz = vz
            if (reorient.reorient_to_asr) {
                def permuted = permuteVoxelsToASR(reorient.raw_orientation, vx, vy, vz)
                eff_vx = permuted[0]; eff_vy = permuted[1]; eff_vz = permuted[2]
            }

            def aniso_ratio = [eff_vx, eff_vy, eff_vz].max() / [eff_vx, eff_vy, eff_vz].min()
            def ds = (params.bigstitcher.fusion_config.downsample ?: 1) as double
            def fused_x = eff_vx * ds
            def fused_y = eff_vy * ds
            def fused_z = eff_vz * ds

            def lines = []
            lines << ""
            lines << "--- ${name} ---"
            lines << "  Original voxel sizes (CZI):  X=${vx}μm, Y=${vy}μm, Z=${vz}μm"
            lines << "  Original orientation:        ${reorient.raw_orientation.toUpperCase()} (convention: 1st=Z, 2nd=Y, 3rd=X)"
            if (reorient.reorient_to_asr) {
                lines << "  ASR reorientation:           YES (${reorient.raw_orientation.toUpperCase()} → ASR)"
                lines << "  Post-ASR voxel sizes:        X=${eff_vx}μm, Y=${eff_vy}μm, Z=${eff_vz}μm"
            } else {
                lines << "  ASR reorientation:           NO"
            }
            lines << "  Anisotropy ratio:            ${String.format('%.1f', aniso_ratio)}x"
            lines << "  Downsample factor:           ${String.format('%.1f', ds)} (uniform)"
            lines << "  Fused voxel sizes:           X=${String.format('%.1f', fused_x)}μm, Y=${String.format('%.1f', fused_y)}μm, Z=${String.format('%.1f', fused_z)}μm"
            lines.join('\n')
        }
    }

    if (do_pipeline) {
        // Extract original voxel sizes from CZI (runs in parallel with makeCziDatasetForBigstitcher)
        getOriginalVoxelSizes(staged_files, fiji_path)
        def ds = (params.bigstitcher.fusion_config.downsample ?: 1) as double
        original_voxel_sizes = getOriginalVoxelSizes.out.voxel_sizes
            .map { name, x, y, z ->
                def key = PathUtils.getBaseKey(name)
                log.info "Voxel sizes for ${name}: X=${x}μm, Y=${y}μm, Z=${z}μm → uniform downsample=${ds}"
                tuple(key, ds, ds, ds)
            }

        // Makes a BigStitcher dataset (xml) from each input: .czi files with BIOP's CZI loader,
        // other formats (.lif, .nd2, .ims, .ome.tiff, ...) with BigStitcher's Bio-Formats loader
        def staged_by_format = staged_files.branch { f ->
            czi: PathUtils.inputFormat(f.name, params.input_format) == 'czi'
            bioformats: true
        }
        makeCziDatasetForBigstitcher(staged_by_format.czi, fiji_path)
        makeBioformatsDatasetForBigstitcher(staged_by_format.bioformats, fiji_path)
        dataset_xml = makeCziDatasetForBigstitcher.out.mix(makeBioformatsDatasetForBigstitcher.out)

        // Add keys to both channels for joining
        xml_with_keys = dataset_xml
            .map { xml_file ->
                def key = PathUtils.getBaseKey(xml_file.toString())
                tuple(key, xml_file)
            }

        images_with_keys = images
            .map { original_path ->
                def key = PathUtils.getBaseKey(original_path.toString())
                tuple(key, original_path.toString(), brainOutputDir(key))
            }

        // Every input is published to --outdir (local or remote)
        publishable_images = images_with_keys

        // Join by key (inner join - only matching items)
        xml_not_stitched_with_original_paths = xml_with_keys
            .join(publishable_images)
            .map { key, xml_file, original_path, output_path ->
                tuple(xml_file, original_path, output_path)
            }

        // Debug: Show the pairing
        xml_not_stitched_with_original_paths.view { xml_file, original_path, output_path ->
            "Will publish ${xml_file.name} to ${output_path}"
        }

        // Publish XML files to output locations
        if (!params.skip_results_transfer) {
            publishInitialXmlToSource(xml_not_stitched_with_original_paths)
        }

        // Channel alignment
        channel_aligned = alignChannelsWithBigstitcher(dataset_xml, fiji_path, params.bigstitcher)

        // Tile alignment 
        tile_aligned = alignTilesWithBigstitcher(channel_aligned.aligned_xml, fiji_path, params.bigstitcher)

        // ICP refinement
        icp_refined = icpRefinementWithBigstitcher(tile_aligned.tile_aligned_xml, fiji_path, params.bigstitcher)

        def xml_out

        // Optional ASR Reorientation
        if (params.bigstitcher.reorientation.reorient_to_asr) {
            reoriented_to_asr = reorientToASRWithBigstitcher(icp_refined.icp_refined_xml, fiji_path, params.bigstitcher)
            xml_out = reoriented_to_asr.asr_xml
        } else {
            xml_out = icp_refined.icp_refined_xml
        }

        // Pair XML files with their original input paths for publishing
        xml_out_with_keys = xml_out
            .map { xml_file ->
                def key = PathUtils.getBaseKey(xml_file.toString())
                tuple(key, xml_file)
            }

        // Reuse publishable_images from earlier (channels can be consumed multiple times)
        xml_with_original_paths = xml_out_with_keys
            .join(publishable_images)
            .map { key, xml_file, original_path, output_path ->
                tuple(xml_file, original_path, output_path)
            }

        // Debug: Show the pairing
        xml_with_original_paths.view { xml_file, original_path, output_path ->
            "Will publish final xml file ${xml_file.name} to ${output_path}"
        }

        // Publish XML files to output locations
        if (!params.skip_results_transfer) {
            publishStitchedXmlToSource(xml_with_original_paths)
        }

        // Join XML with per-axis downsample factors for fusion
        xml_out_with_ds = xml_out
            .map { xml_file ->
                def key = PathUtils.getBaseKey(xml_file.toString())
                tuple(key, xml_file)
            }
            .join(original_voxel_sizes)
            .map { key, xml_file, ds_x, ds_y, ds_z ->
                tuple(xml_file, ds_x, ds_y, ds_z)
            }

        // Fuse image - always splits by channel, with per-axis downsampling
        fused_images = fuseBigStitcherDataset(
            xml_out_with_ds.map { it[0] },
            fiji_path,
            params.bigstitcher,
            xml_out_with_ds.map { it[1] },
            xml_out_with_ds.map { it[2] },
            xml_out_with_ds.map { it[3] }
        )

        // Publish fused channel TIFFs to analysis output (ch0/, ch1/, etc.)
        if (!params.skip_results_transfer) {
            fused_with_keys = fused_images.named_fused_images
                .map { base_name, channel_files ->
                    def key = PathUtils.getBaseKey(base_name)
                    tuple(key, base_name, channel_files)
                }

            fused_with_output = fused_with_keys
                .join(publishable_images)
                .map { key, base_name, channel_files, original_path, output_path ->
                    tuple(base_name, channel_files, output_path)
                }

            publishFusedChannelsToSource(fused_with_output)
        }

        // Fused voxel sizes (from the first fused channel): used by brainreg and by cellfinder
        image_processing = fused_images.named_fused_images
            .map { base_name, channel_files ->
                // Get first channel for voxel size detection
                def file_list = channel_files instanceof List ? channel_files : [channel_files]
                def sorted_files = file_list.sort { it.name }
                def first_channel = sorted_files[0]
            
                // Return tuple with all info needed for this image
                return tuple(base_name, channel_files, first_channel)
            }
    
        // Debug: Show what we're processing
        image_processing.view { base_name, channel_files, first_channel ->
            "Processing image: ${base_name} with ${(channel_files instanceof List ? channel_files : [channel_files]).size()} channels, using ${first_channel.name} for voxel sizes"
        }
    
        // Get voxel sizes for each image
        voxel_results = getVoxelSizes(
            image_processing.map { base_name, channel_files, first_channel -> first_channel },
            fiji_path
        )
        // (key, x, y, z) in um
        voxel_with_keys = voxel_results.voxel_sizes
            .map { voxel_name, x, y, z ->
                def key = PathUtils.getBaseKey(voxel_name)
                tuple(key, x, y, z)
            }

        // ---------------------------------------------------------------------
        // Cell detection (Kuma GPU) on OME-Zarrs on the shared storage. The signal
        // channel is always converted; the background channel too when cellfinder is used.
        // Needs the shared storage (sharedOutdir); without it there is nothing to run on.
        // ---------------------------------------------------------------------
        def has_shared = sharedOutdir() != null
        def detectors = has_shared ? detectorList() : []
        // Where the detectors run: 'kuma' (GPU cluster over SSH, the default) or 'local'
        // (this machine, CPU; spotiflow only)
        def runner = params.detection_runner?.toString()?.trim()?.toLowerCase()
        if (!(runner in ['kuma', 'local'])) {
            error "--detection_runner must be kuma or local, got '${params.detection_runner}'"
        }
        if (runner == 'kuma' && detectors.any { det -> runsDetector(det) } && !params.kuma_host) {
            error "Detection runs on a GPU cluster over SSH: set --kuma_host user@gpu-login-node (set by -profile epfl), " +
                  "use --detection_runner local (spotiflow on this machine), or use --skip_detection"
        }
        if (runner == 'local' && 'cellfinder' in detectors && runsDetector('cellfinder')) {
            error "cellfinder runs only on the GPU cluster (--detection_runner kuma). Use --detectors spotiflow, or --skip_cellfinder"
        }
        def spotiflow_model_path = "${params.models_dir}/${params.spotiflow_model}"
        // A missing model is downloaded (spotiflow_model_url) into models_dir before detection;
        // a model already in place is used as it is
        def spotiflow_model_missing = !file(spotiflow_model_path).exists()
        if ('spotiflow' in detectors && runsDetector('spotiflow') && spotiflow_model_missing && !params.spotiflow_model_url) {
            error "No spotiflow model at ${spotiflow_model_path} and no --spotiflow_model_url to download it from: " +
                  "put the model folder there, or set --models_dir / --spotiflow_model (see docs/detection.md)"
        }
        def sig_ch = params.detection_signal_channel as int
        def bg_ch = params.detection_background_channel as int
        def zarr_channels = [sig_ch]
        if ('cellfinder' in detectors) zarr_channels << bg_ch
        zarr_channels = zarr_channels.unique()

        // Convert the fused TIFFs to OME-Zarr on local cluster storage
        if (!params.skip_ome_zarr && has_shared) {
            // One (key, channel tiff, zarr path) per brain and converted channel
            tiffs_for_zarr = fused_images.named_fused_images
                .flatMap { base_name, channel_files ->
                    def file_list = channel_files instanceof List ? new ArrayList(channel_files) : [channel_files]
                    def key = PathUtils.getBaseKey(base_name)
                    zarr_channels.collect { ch ->
                        def tiff = file_list.find { it.name.endsWith("_C${ch}.tiff") || it.name.endsWith("_C${ch}.tif") }
                        if (!tiff) log.warn "No fused _C${ch} channel for ${key} - no ch${ch}.ome.zarr"
                        tiff ? tuple(key, tiff, zarrPath(key, ch)) : null
                    }.findAll { it != null }
                }

            ome_zarr_env = omeZarrEnvInstall()
            convertTiffToOmeZarr(ome_zarr_env, tiffs_for_zarr)
            publishOmeZarr(convertTiffToOmeZarr.out.zarr_result)
        }

        // (key, zarr path) of a channel: just published, or (--skip_ome_zarr) the zarr
        // already on /work, which lets you re-run detection without re-converting.
        // Keys come from all inputs (--brain_id or --input).
        if (!params.skip_ome_zarr && has_shared) {
            signal_zarrs = publishOmeZarr.out.published
                .filter { key, zarr -> zarr.toString() == zarrPath(key, sig_ch) }
            background_zarrs = publishOmeZarr.out.published
                .filter { key, zarr -> zarr.toString() == zarrPath(key, bg_ch) }
        } else {
            signal_zarrs = images_with_keys.map { key, original_path, output_path -> tuple(key, zarrPath(key, sig_ch)) }
            background_zarrs = images_with_keys.map { key, original_path, output_path -> tuple(key, zarrPath(key, bg_ch)) }
        }

        detection_runs = Channel.empty()

        if ('spotiflow' in detectors && runsDetector('spotiflow')) {
            spotiflow_input = signal_zarrs.map { key, zarr ->
                tuple(key, zarr, detectionDir(key, params.spotiflow_version))
            }
            spotiflow_model = spotiflow_model_missing
                ? downloadSpotiflowModel()
                : channel.value(file(spotiflow_model_path))
            if (runner == 'local') {
                spotiflow_env = spotiflowEnvInstall()
                spotiflowDetectLocal(
                    spotiflow_env,
                    spotiflow_input.combine(spotiflow_model).map { key, zarr, out_dir, model ->
                        tuple(key, file(zarr), zarr, model, spotiflow_model_path, out_dir)
                    })
                publishLocalDetections(spotiflowDetectLocal.out.detections)
                detection_runs = detection_runs.mix(publishLocalDetections.out.detections)
            } else {
                // The GPU job reads the model from models_dir: when it is being downloaded, wait for it
                spotiflowDetectKuma(spotiflow_model_missing
                    ? spotiflow_input.combine(spotiflow_model).map { key, zarr, out_dir, _model -> tuple(key, zarr, out_dir) }
                    : spotiflow_input)
                detection_runs = detection_runs.mix(spotiflowDetectKuma.out.detections)
            }
        }

        if ('cellfinder' in detectors && runsDetector('cellfinder')) {
            cellfinder_input = signal_zarrs
                .join(background_zarrs)
                .join(voxel_with_keys)
                .filter { key, sig_zarr, bg_zarr, x, y, z ->
                    def ok = params.skip_ome_zarr ? file(bg_zarr).exists() : true
                    if (!ok) log.warn "No background zarr ${bg_zarr} - skipping cellfinder for ${key} (run without --skip_ome_zarr to create it)"
                    ok
                }
                .map { key, sig_zarr, bg_zarr, x, y, z ->
                    tuple(key, sig_zarr, bg_zarr, z, y, x, detectionDir(key, params.cellfinder.version))
                }
            cellfinderDetectKuma(cellfinder_input)
            detection_runs = detection_runs.mix(cellfinderDetectKuma.out.detections)
        }
    }

    // Registration is skipped: stop after fusion
    if (do_pipeline && params.skip_registration) {
        log.info "========================================="
        log.info "  SKIP REGISTRATION - stopping after fusion"
        log.info "========================================="
    }

    if (do_registration) {
        // image_processing and voxel_with_keys (fused voxel sizes) come from the block above

        // brainreg env is needed by organizeChannelsForBrainreg (uses tifffile to
        // pre-split each channel into a directory of 2D slices, which lets brainreg
        // dispatch to its parallel slice-wise loader).
        brainreg_install = brainregEnvInstall()
        atlas_cache = downloadAtlas(brainreg_install, params.brainreg.atlas)

        // Organize channels for brainreg for each image
        organized_channels = organizeChannelsForBrainreg(
            image_processing.map { base_name, channel_files, first_channel -> tuple(base_name, channel_files) },
            params.brainreg.channel_used_for_registration,
            brainreg_install
        )

        // Combine everything for brainreg input using explicit key-based join
        organized_with_keys = organized_channels.organized_channels
            .map { primary, additional, base_name, primary_basename ->
                def key = PathUtils.getBaseKey(base_name)
                tuple(key, primary, additional, base_name, primary_basename)
            }

        brainreg_input = organized_with_keys
            .join(voxel_with_keys)
            .map { key, primary, additional, base_name, primary_basename, x, y, z ->
                tuple(primary, additional, base_name, primary_basename, x, y, z)
            }
    
        // Debug: View what will be processed
        brainreg_input.view { primary, additional, name, primary_basename, x, y, z ->
            "Ready for brainreg: ${name} (primary=${primary_basename}) with voxel sizes: X=${x}μm, Y=${y}μm, Z=${z}μm"
        }

        // CREATE PARAMETER SWEEP COMBINATIONS using Nextflow channels
        bending_energy_ch = Channel.fromList(ensureList(params.brainreg.bending_energy_weight))
        grid_spacing_ch = Channel.fromList(ensureList(params.brainreg.grid_spacing))
        smoothing_sigma_ch = Channel.fromList(ensureList(params.brainreg.smoothing_sigma_floating))
    
        // Combine all parameter channels to create all combinations NOTE: it's a nextflow channel, not an image channel!
        param_combinations = bending_energy_ch
            .combine(grid_spacing_ch)
            .combine(smoothing_sigma_ch)
            .map { bending, grid, sigma ->
                [
                    // atlas isn't swept (still a single value from config), but it's
                    // included here so it flows into copyResultsToImageFolder's
                    // paramsString -- otherwise two runs that only differ by atlas
                    // would publish to the same folder name and silently overwrite
                    // each other's results.
                    atlas: params.brainreg.atlas,
                    bending_energy_weight: bending,
                    grid_spacing: grid,
                    smoothing_sigma_floating: sigma
                ]
            }

        // Log the parameter combinations that will be tested
        param_combinations.view { combo ->
            "Parameter combination: atlas=${combo.atlas}, bending_energy_weight=${combo.bending_energy_weight}, grid_spacing=${combo.grid_spacing}, smoothing_sigma_floating=${combo.smoothing_sigma_floating}"
        }
    
        // Cross brainreg input with parameter combinations
        brainreg_sweep_input = brainreg_input.combine(param_combinations)

        // Run brainreg with primary and additional channels
        // (brainreg_install and atlas_cache were created above so organize step
        // could share the same env)
        // Pass only the params brainreg actually uses: passing the whole params map
        // would make the task hash depend on every parameter, so any unrelated
        // change (new brain_id, a skip flag) would re-run all registrations on -resume.
        brr = brainregRunRegistration(brainreg_install,
                               atlas_cache,
                               brainreg_sweep_input,
                               [brainreg: params.brainreg,
                                reorientation: params.bigstitcher.reorientation])

        // Process the first channel: extract the first element of each tuple
        def processed_results = brr.named_results.map { it ->
            def key = PathUtils.getBaseKey(it[0])
            tuple(key, it[1], it[2])
        }

        // Construct output paths for each brain using publishable_images (which carries output_path)
        def processed_images = publishable_images.map { key, original_path, output_path ->
            tuple(key, original_path, output_path)
        }

        // Combine the channels by the key to get all combinations
        result_and_paths = processed_results
            .combine(processed_images, by: 0)
            .map { key, combo, result_files, original_path, output_path ->
                tuple(key, output_path, combo, result_files, original_path)
            }

        if (!params.skip_registration_transfer) {
            copyResultsToImageFolder(result_and_paths)
        }
    }

    // ---------------------------------------------------------------------
    // Registration selection: score every run of the sweep of a brain, pick the
    // best, draw the QC figures and publish the best run as best_registration/.
    // Then push every detector's detections into atlas space through the chosen
    // registration (whatever its verdict; the verdict is written next to the
    // points in registration_choice.json and detection_info.json).
    // ---------------------------------------------------------------------
    if (do_selection) {
        // A brain moves on as soon as all of its own variants are done; with
        // errorStrategy 'ignore' a failed variant only shrinks the group.
        def n_combos = ensureList(params.brainreg.bending_energy_weight).size() *
                       ensureList(params.brainreg.grid_spacing).size() *
                       ensureList(params.brainreg.smoothing_sigma_floating).size()
        variants_by_brain = brr.variant_dir
            .map { image_name, combo, dir ->
                def key = PathUtils.getBaseKey(image_name)
                tuple(key, variantName(key, combo), dir)
            }
            .groupTuple(size: n_combos, remainder: true)

        regqc_env = regQcEnvInstall()
        selectBestRegistration(regqc_env, atlas_cache, variants_by_brain)

        if (!params.skip_registration_transfer) {
            publishRegistrationQcToSource(
                selectBestRegistration.out.qc
                    .join(publishable_images)
                    .map { key, qc_dir, original_path, output_path ->
                        tuple(key, qc_dir, output_path, "registration")
                    })
        }

        // (key, selected variant name, its brainreg_output dir, evaluation.json)
        selected_registration = selectBestRegistration.out.selected
            .join(variants_by_brain)
            .map { key, selected, evaluation, names, dirs ->
                def name = selected.trim()
                def dir_list = dirs instanceof List ? dirs : [dirs]
                // variantName() returns a GString, which never equals a String, so
                // compare as Strings; a -1 index would silently pick the last dir.
                def idx = names.collect { it.toString() }.indexOf(name)
                if (idx < 0) error "Selected variant ${name} not among ${key}'s variants"
                tuple(key, name, dir_list[idx], evaluation)
            }

        // best_registration/: every file of the chosen run + its QC figure +
        // registration_choice.json (registration/ keeps all runs)
        recordBestRegistration(
            selected_registration
                .join(selectBestRegistration.out.qc)
                .map { key, name, dir, evaluation, qc_dir ->
                    tuple(key, name, dir, qc_dir, brainOutputDir(key))
                })

        if (!params.skip_registration_transfer) {
            publishBestRegistrationToSource(
                recordBestRegistration.out.files
                    .join(publishable_images)
                    .map { key, files, original_path, output_path ->
                        tuple(key, files instanceof List ? files : [files], output_path, "best_registration")
                    })
        }
    }

    if (do_points) {
        def sig_csv = "ch${params.detection_signal_channel}.csv"

        // Detections as (key, detector, version, det_dir): from the detectors run
        // above, plus existing ones for the detectors that were skipped
        reused_detections = images_with_keys.flatMap { key, original_path, output_path ->
            detectorList().findAll { det -> !runsDetector(det) }.collect { det ->
                def version = detectorVersion(det)
                tuple(key, det, version, existingDetectionDir(key, version))
            }
        }
        all_detections = detection_runs
            .mix(reused_detections)
            .filter { key, det, version, det_dir ->
                def ok = file("${det_dir}/${sig_csv}").exists()
                if (!ok) log.warn "No detections at ${det_dir}/${sig_csv} - skipping points-to-atlas of ${det} for ${key}"
                ok
            }

        // One points-to-atlas per brain and detector
        no_detection_run = file("${projectDir}/assets/NO_DETECTION_RUN")
        points_input = selected_registration
            .join(recordBestRegistration.out.record)
            .combine(all_detections, by: 0)
            .map { key, name, dir, evaluation, record, det, version, det_dir ->
                def zarr = zarrPath(key, params.detection_signal_channel)
                def zarr_meta = file("${zarr}/0/.zarray").exists() ? file("${zarr}/0/.zarray") : file("${zarr}/0/zarr.json")
                def run_json = file("${det_dir}/detection_run.json")
                tuple(key, name, dir, evaluation, record, det, version, file("${det_dir}/${sig_csv}"),
                      run_json.exists() ? run_json : no_detection_run, zarr_meta, det_dir)
            }
        transformPointsToAtlas(brainreg_install, atlas_cache, points_input)

        // When the shared storage is --outdir itself (local runs) the points are already in place
        if (!params.skip_results_transfer && sharedOutdir() != outdir()) {
            publishDetectionsToSource(
                transformPointsToAtlas.out.points
                    .combine(publishable_images, by: 0)
                    .map { key, version, det_dir, point_files, original_path, output_path ->
                        def files = point_files instanceof List ? point_files : [point_files]
                        def extra = [sig_csv, 'detection_run.json', 'cellfinder_blocks.csv']
                            .collect { file("${det_dir}/${it}") }
                            .findAll { it.exists() }
                        tuple(key, files + extra, output_path, "detection/${version}")
                    })
        }
    }

    onComplete:
    sendRunSummary()
}

// OME-Zarr-only mode (run with --ome_zarr_only): skip stitching/fusion/brainreg entirely and convert
// already-fused ch1 TIFFs (published under <outdir>/<key>/ch1/) straight to OME-Zarr on the
// shared storage.
//
// Usage:
//   nextflow run main.nf --ome_zarr_only -profile epfl \
//       --brain_id MS190,MS191,MS192 --outdir <host>:/mnt/lsens-analysis/First_Last
workflow omeZarrOnly {
    if (!params.brain_id) {
        error "omeZarrOnly requires --brain_id (comma-separated, e.g. --brain_id MS190,MS191)"
    }
    if (!outdir()) {
        error "omeZarrOnly requires --outdir (the folder the fused channels were published to)"
    }
    if (!sharedOutdir()) {
        error "omeZarrOnly requires shared storage for the OME-Zarr: set --shared_base or --shared_outdir"
    }

    def keys = params.brain_id.split(',').collect { it.trim() }
    log.info "OME-Zarr-only conversion for: ${keys.join(', ')} (from ${outdir()})"

    // Stage the already-fused ch1 TIFF of each brain from the results folder
    stage_inputs = Channel.fromList(keys).map { key ->
        tuple(key, "${brainOutputDir(key)}/ch1")
    }
    staged = stageFusedCh1(stage_inputs)

    // Pair each staged TIFF with its target zarr path
    convert_inputs = staged.staged.map { key, ch1_tiff ->
        tuple(key, ch1_tiff, zarrPath(key, 1))
    }

    ome_zarr_env = omeZarrEnvInstall()
    convertTiffToOmeZarr(ome_zarr_env, convert_inputs)
    publishOmeZarr(convertTiffToOmeZarr.out.zarr_result)
}

// ---------------------------------------------------------------------------
// Run summary / failure notification.
//
// With errorStrategy 'ignore' (see nextflow.config) a failing brain no longer
// aborts the batch — it just drops out. This handler runs once at the end and
// reports, for every failed task: WHICH (brain + process, from the task tag),
// WHERE (the work directory) and WHY (the tail of that task's .command.err).
// It always writes a report file; emailing it is best-effort.
// ---------------------------------------------------------------------------
// Run reports go to --report_dir (default reports/), relative to the launch dir.
def reportPath(name) {
    def dir = params.report_dir.toString()
    return file(dir.startsWith('/') ? "${dir}/${name}" : "${workflow.launchDir}/${dir}/${name}")
}

// Value of column `k` in a split trace row (empty if the column is missing).
def traceField(idx, row, k) {
    return idx.containsKey(k) && idx[k] < row.size() ? row[idx[k]] : ''
}

// Called from the `onComplete:` section of the workflows (Nextflow >= 26
// strict syntax no longer allows a top-level `workflow.onComplete { }`).
def sendRunSummary() {
    def lines = []
    lines << "Nextflow run summary"
    lines << "===================="
    lines << "run name   : ${workflow.runName}"
    lines << "command    : ${workflow.commandLine}"
    lines << "brains     : ${params.brain_id ?: params.input}"
    lines << "started    : ${workflow.start}"
    lines << "completed  : ${workflow.complete}"
    lines << "duration   : ${workflow.duration}"
    lines << ""

    // Parse the fixed-name trace for failed/aborted tasks.
    def failed = []
    def traceFile = reportPath('pipeline_trace.txt')
    if (traceFile.exists()) {
        def rows = traceFile.readLines()
        if (rows.size() > 1) {
            def idx = [:]
            rows[0].split('\t').eachWithIndex { h, i -> idx[h] = i }
            rows.drop(1).each { row ->
                def c = row.split('\t')
                if (traceField(idx, c, 'status') in ['FAILED', 'ABORTED']) {
                    failed << [name: traceField(idx, c, 'name'), status: traceField(idx, c, 'status'),
                               exit: traceField(idx, c, 'exit'), workdir: traceField(idx, c, 'workdir')]
                }
            }
        }
    } else {
        lines << "(no trace file found at ${traceFile} — cannot list per-task failures)"
    }

    if (failed) {
        lines << "FAILED / ABORTED TASKS: ${failed.size()}"
        lines << "------------------------------------------------------------"
        failed.each { f ->
            lines << ""
            lines << "WHICH   : ${f.name}"            // process + tag (includes brain id)
            lines << "STATUS  : ${f.status} (exit ${f.exit})"
            lines << "WHERE   : ${f.workdir}"
            def errf = f.workdir ? file("${f.workdir}/.command.err") : null
            def logf = f.workdir ? file("${f.workdir}/.command.log") : null
            def src = (errf && errf.exists() && errf.size() > 0) ? errf
                    : (logf && logf.exists() ? logf : null)
            if (src) {
                lines << "WHY     : last lines of ${src.name} —"
                src.readLines().takeRight(20).each { lines << "    ${it}" }
            } else {
                lines << "WHY     : no .command.err/.command.log in work dir"
            }
        }
    } else if (traceFile.exists()) {
        lines << "All tasks completed successfully — no failures."
    }

    def report = lines.join('\n')

    // Always write the report next to where the pipeline was launched.
    def reportFile = reportPath("pipeline_failures_${workflow.runName}.txt")
    reportFile.parent.mkdirs()
    reportFile.text = report
    log.info "Run summary written to: ${reportFile}"
    // Failed tasks are ignored (base.config), so the run can still end with exit status 0
    if (failed) {
        log.warn "${failed.size()} task(s) FAILED and were skipped, with the steps after them: " +
                 "the results are incomplete. Details: ${reportFile}"
    }

    // Best-effort notification; never let a mail problem crash the handler.
    // The login nodes' sendmail has no relay (mail is queued and never leaves)
    // and EPFL's SMTP relay requires authentication, so the notice goes out
    // through Slurm's own job mail instead: a one-minute job whose name is the
    // subject. Slurm mails only the name and state, so the subject stays short
    // and the details are in the report file (pipeline_failures_<run>.txt).
    // Nextflow >= 26 keeps `--notify_email false` as the string 'false'
    // (the default is a string), so reject boolean-like strings explicitly.
    def notify = params.notify_email?.toString()?.trim()
    if (notify && !(notify.toLowerCase() in ['true', 'false', 'null'])) {
        def tag = failed ? "FAILURES (${failed.size()})" : 'OK'
        def subject = "[nextflow] ${tag}: ${params.brain_id ?: 'run'}"
            .replaceAll(/[^\w\s\[\]():,.+-]/, '_')
        def cmd = ['sbatch', '--parsable', "--job-name=${subject}", '--mail-type=END',
                   "--mail-user=${params.notify_email}", '--partition=standard',
                   '--time=00:01:00', '--cpus-per-task=1', '--mem=100M',
                   '--output=/dev/null', '--error=/dev/null', '--wrap=true']
        try {
            def proc = cmd.collect { it.toString() }.execute()
            def out = new StringBuilder()
            def err = new StringBuilder()
            proc.waitForProcessOutput(out, err)
            if (proc.exitValue() == 0) {
                log.info "Summary notice for ${params.notify_email} sent via Slurm mail job ${out.toString().trim()}"
            } else {
                log.warn "Could not submit the Slurm mail job (${err.toString().trim()}). Report is at ${reportFile}"
            }
        } catch (Exception e) {
            log.warn "Could not submit the Slurm mail job (${e.message}). Report is at ${reportFile}"
        }
    }
}