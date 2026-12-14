# Extract the input files a source needs from the release's
# "GitHub Input Files.zip" (the datapath tree), keeping their relative paths.
extract_inputs <- function(zip, pattern, exdir) {
  members <- utils::unzip(zip, list = TRUE)$Name
  wanted <- members[grepl(pattern, members)]
  if (!length(wanted)) stop("extract_inputs: no members match ", pattern, call. = FALSE)
  utils::unzip(zip, files = wanted, exdir = exdir, overwrite = TRUE)
  file.path(exdir, wanted)
}

# Directory (with trailing "/") that holds a set of extracted files.
input_dir <- function(files) {
  dir <- unique(dirname(files))
  if (length(dir) != 1) stop("input_dir: files span ", length(dir), " directories", call. = FALSE)
  paste0(dir, "/")
}

write_parity_report <- function(parity, path) {
  dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
  utils::write.csv(parity$unmatched, path, row.names = FALSE, na = "")
  summary_path <- sub("[.]csv$", "_summary.csv", path)
  utils::write.csv(parity$summary, summary_path, row.names = FALSE)
  c(path, summary_path)
}
