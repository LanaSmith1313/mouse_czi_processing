#@String image_file
#@String xml_out
#@String out_dir

// Define a BigStitcher dataset from any single file Bio-Formats can read (.lif, .nd2, .ims,
// .ome.tiff, .vsi, ...), with BigStitcher's "Automatic Loader (Bioformats based)".
// Series are tiles, channels are channels, tile positions come from the file's metadata, and the
// raw data is read in place (virtually, no resaving). Option names are those of
// multiview-reconstruction 7.x (Define_Multi_View_Dataset / FileListDatasetDefinition).
run("Define Multi-View Dataset",
	"define_dataset=[Automatic Loader (Bioformats based)] " +
	"project_filename=[" + xml_out + "] " +
	"path=[" + image_file + "] " +
	"exclude=10 " +
	"bioformats_series_are?=Tiles " +
	"bioformats_channels_are?=Channels " +
	"move_tiles_to_grid_(per_angle)?=[Do not move Tiles to Grid (use Metadata if available)] " +
	"how_to_store_input_images=[Load raw data directly (no resaving)] " +
	"load_raw_data_virtually " +
	"metadata_save_path=[file:" + out_dir + "] " +
	"image_data_save_path=[file:" + out_dir + "]");
