process setupFiji {
    tag 'fiji-setup'
    
    // This tells Nextflow to store results in the specified directory
    storeDir params.fiji_cache_dir
    
    output:
    path "fiji_installation", emit: fiji_ready
    
    when:
    !file("${params.fiji_cache_dir}/fiji_installation").exists()
    
    script:
    """
    # wget and unzip are needed to install Fiji
    for tool in wget unzip; do
        if ! command -v \$tool &> /dev/null; then
            echo "ERROR: '\$tool' is not installed. Install it (e.g. 'sudo apt install \$tool') and run again."
            exit 1
        fi
    done

    # Download and setup Fiji (work in current directory). The 'latest' distribution bundles
    # Java 21; the 'stable' one bundles Java 8, which the current PTBIOP and BigStitcher
    # plugins no longer run on (UnsupportedClassVersionError). It unpacks to Fiji/: keep the
    # Fiji.app folder name the other steps use.
    wget https://downloads.imagej.net/fiji/latest/fiji-latest-linux64-jdk.zip
    unzip -q fiji-latest-linux64-jdk.zip
    rm fiji-latest-linux64-jdk.zip
    mv Fiji Fiji.app

    # Change to Fiji.app directory before running commands
    cd Fiji.app

    # Update Fiji twice (no --ij2: the fiji-linux-x64 launcher passes it on to the updater,
    # which then only prints its usage)
    ./fiji-linux-x64 --headless --update update
    ./fiji-linux-x64 --headless --update update

    # Activate update sites
    ./fiji-linux-x64 --update add-update-sites "PTBIOP" "https://biop.epfl.ch/Fiji-Update/" "Zeiss Quick Start Reader" "https://biop.epfl.ch/Fiji-CZI/" "BigStitcher" "https://sites.imagej.net/BigStitcher/"

    # Update with new sites
    ./fiji-linux-x64 --headless --update update

    # bigdataviewer-biop-tools 0.16.0 (AlphaSourceHelper) refers to
    # com.amazonaws.services.kms.model.UnsupportedOperationException, from the AWS SDK v1,
    # which current Fiji no longer ships (it has the v2 SDK). Without it the fusion fails with
    # NoClassDefFoundError. Remove these two jars once biop-tools fixes the import.
    AWS_V1=1.12.797
    for artifact in aws-java-sdk-core aws-java-sdk-kms; do
        wget -q -P jars "https://repo1.maven.org/maven2/com/amazonaws/\${artifact}/\${AWS_V1}/\${artifact}-\${AWS_V1}.jar"
    done

    # Create a marker directory
    cd ..
    mkdir fiji_installation
    mv Fiji.app fiji_installation/
    touch fiji_installation/setup_complete
    """
}

