# Compare a rebuilt stage table with the released one by source_hash.

hash_parity <- function(new, ref, hashing_cols = toxval.config()$hashing_cols) {
  matched <- intersect(new$source_hash, ref$source_hash)
  only_new <- new[!new$source_hash %in% ref$source_hash, , drop = FALSE]
  only_ref <- ref[!ref$source_hash %in% new$source_hash, , drop = FALSE]
  summary <- data.frame(
    n_new = nrow(new), n_ref = nrow(ref), matched = length(matched),
    only_new = nrow(only_new), only_ref = nrow(only_ref),
    chemical_id_mismatch = parity_chemical_id_mismatch(new, ref)
  )
  list(summary = summary, unmatched = parity_unmatched(only_new, only_ref, hashing_cols))
}

# For rows matched on source_hash, count chemical_id disagreements.
parity_chemical_id_mismatch <- function(new, ref) {
  m <- merge(new[, c("source_hash", "chemical_id")], ref[, c("source_hash", "chemical_id")],
             by = "source_hash", suffixes = c("_new", "_ref"))
  # NA on either side counts as a mismatch
  sum(!mapply(identical, m$chemical_id_new, m$chemical_id_ref))
}

# Pair unmatched rows from both sides on a loose key and list which hashing
# columns differ. toxval_numeric is compared as a number, because the dump
# stores decimal(39,19) text ("0.0003000000000000000") and R holds 3e-04.
parity_unmatched <- function(only_new, only_ref, hashing_cols) {
  key <- c("name", "casrn", "toxval_type", "toxval_subtype", "toxval_units")
  cols <- intersect(hashing_cols, intersect(names(only_new), names(only_ref)))
  a <- only_new[, cols, drop = FALSE]
  b <- only_ref[, cols, drop = FALSE]
  a[] <- lapply(a, as.character)
  b[] <- lapply(b, as.character)
  a$side_row_new <- seq_len(nrow(a))
  b$side_row_ref <- seq_len(nrow(b))
  pairs <- merge(a, b, by = key, all = TRUE, suffixes = c("_new", "_ref"))
  other <- setdiff(cols, key)
  pairs$differs <- vapply(seq_len(nrow(pairs)), function(i) {
    if (is.na(pairs$side_row_new[i])) return("only in v9.7.0")
    if (is.na(pairs$side_row_ref[i])) return("only in rebuild")
    d <- other[vapply(other, function(col) {
      x <- pairs[[paste0(col, "_new")]][i]
      y <- pairs[[paste0(col, "_ref")]][i]
      if (col == "toxval_numeric") return(!isTRUE(all.equal(as.numeric(x), as.numeric(y))))
      !identical(x, y)
    }, logical(1))]
    if (length(d)) paste(d, collapse = "; ") else "hash input identical (check hashing)"
  }, character(1))
  pairs[order(pairs$name, pairs$toxval_type), c(key, "differs", setdiff(names(pairs), c(key, "differs")))]
}

assert_parity <- function(parity) {
  s <- parity$summary
  if (s$only_new > 0 || s$only_ref > 0 || s$chemical_id_mismatch > 0) {
    stop("RSL parity failed: ", s$matched, " matched, ", s$only_new, " only in rebuild, ",
         s$only_ref, " only in v9.7.0, ", s$chemical_id_mismatch,
         " chemical_id mismatches. See the parity report.", call. = FALSE)
  }
  s
}
