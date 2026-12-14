# Database-free version of source_prep_and_load() up to the source_hash.
#
# Mirrors R/source_prep_and_load.R and R/toxval_source.hash.and.load.R step by
# step, replacing the three database calls:
#   create_source_table_SQL()  -> only its column-name normalisation
#   desc <table>               -> text_cols from the reference schema
#   source_chemical.process()  -> chemical_id computed from the fixed prefix
# Steps whose failure would call browser() in the original stop here instead.

stage_prepare <- function(res, source, text_cols, chem_prefix,
                          hashing_cols = toxval.config()$hashing_cols) {
  # create_source_table_SQL(): name normalisation (same order of operations)
  names(res) <- names(res) %>%
    gsub("[[:space:]]|[.]", "_", .) %>%
    stringr::str_squish() %>%
    tolower()

  # Setting default columns
  res <- as.data.frame(res)
  res$source <- source
  res$parent_chemical_id <- "-"
  if (!"qc_status" %in% names(res)) res$qc_status <- "not determined"

  # General fixes to non-ascii and encoding
  res <- fix.non_ascii.v2(res, source)
  res <- source_fix_encoding(res, text_cols = intersect(text_cols, names(res)))
  stage_assert_ascii(res, hashing_cols)

  # source_chemical.process(): chemical_id from the raw casrn + name
  res$chemical_id <- stage_chemical_id(res$casrn, res$name, chem_prefix)

  # Set the default values for missing data
  res <- source_set_defaults(res, source)

  # toxval_source.hash.and.load(): hash with the given hashing columns
  res$source_hash <- source_hash_vectorized(res, hashing_cols = hashing_cols)$source_hash
  res$parent_hash <- "-"
  dup <- res$source_hash[duplicated(res$source_hash)]
  if (length(dup)) {
    stop("stage_prepare: ", length(dup), " duplicate source_hash value(s), e.g. ", dup[1],
         call. = FALSE)
  }
  tibble::as_tibble(res)
}

# Same formula as source_chemical.process(): prefix + xxhash64 of raw casrn
# pasted to raw name, computed once per distinct pair.
stage_chemical_id <- function(casrn, name, chem_prefix) {
  key <- paste0(casrn, name)
  ukey <- unique(key)
  ids <- vapply(ukey, function(k) {
    digest::digest(k, algo = "xxhash64", serialize = FALSE)
  }, character(1), USE.NAMES = FALSE)
  paste0(chem_prefix, "_", ids[match(key, ukey)])
}

# fix.non_ascii.v2() calls browser() when it cannot convert a value, which is
# a no-op in a non-interactive run and leaves the value unchanged. Stop
# instead, naming the column and value.
stage_assert_ascii <- function(res, cols) {
  for (col in intersect(cols, names(res))) {
    x <- as.character(res[[col]])
    bad <- !is.na(x) & !stringi::stri_enc_isascii(x)
    if (any(bad)) {
      stop("stage_prepare: non-ASCII value left in hashed column '", col, "': ",
           x[bad][1], call. = FALSE)
    }
  }
  invisible(TRUE)
}
