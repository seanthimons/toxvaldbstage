# Chemical identity through concert, seeded with the v9.7.0 DTXSIDs.
#
# concert takes the place of the hand DSSTox curation step. The v9.7.0
# source_chemical DTXSIDs go in as `source_dtxsid` evidence: concert checks
# each one against its own name and CAS lookups, accepts it when they agree,
# and sends it to review (pending) when they do not.

blank_to_na <- function(x) {
  x <- as.character(x)
  x[is.na(x) | trimws(x) %in% c("", "-", "NA")] <- NA_character_
  x
}

# One row per chemical_id, in chemical_id order so the file is stable.
write_concert_input <- function(stage, ref_chemical, source, path) {
  chem <- unique(stage[, c("chemical_id", "name", "casrn")])
  if (anyDuplicated(chem$chemical_id)) {
    stop("write_concert_input: a chemical_id has more than one name/casrn", call. = FALSE)
  }
  chem <- chem[order(chem$chemical_id), ]
  seed <- ref_chemical$dtxsid[match(chem$chemical_id, ref_chemical$chemical_id)]
  input <- data.frame(
    chemical_id = chem$chemical_id,
    name = chem$name,
    casrn = blank_to_na(chem$casrn),
    source = source,
    source_dtxsid = blank_to_na(seed)
  )
  dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
  utils::write.csv(input, path, row.names = FALSE, na = "")
  path
}

# Run one concert iteration and return its identity result per chemical_id.
run_concert <- function(decisions, input, out_dir) {
  d <- new.env()
  sys.source(decisions, envir = d)
  if (!identical(normalizePath(d$input_path), normalizePath(input))) {
    stop("run_concert: ", decisions, " reads ", d$input_path, ", not ", input, call. = FALSE)
  }
  t0 <- Sys.time()
  res <- concert::curate_iterate(decisions, out_dir = out_dir, verbose = FALSE)
  secs <- as.numeric(difftime(Sys.time(), t0, units = "secs"))
  # concert reuses a cached search even when some lookups failed in it
  if (NROW(res$state$search_failures)) {
    stop("run_concert: ", NROW(res$state$search_failures), " CompTox/PubChem lookups failed; ",
         "delete ", file.path(out_dir, "cache"), " and rerun once the service recovers", call. = FALSE)
  }
  rs <- concert::init_resolution_state(res$state$resolution_state)
  review <- concert::identity_review_state(rs)
  ids <- as.character(rs$chemical_id)
  expected <- utils::read.csv(input, colClasses = "character")$chemical_id
  if (anyDuplicated(ids) || !setequal(ids, expected)) {
    stop("run_concert: concert rows do not map one-to-one onto the input chemical_ids", call. = FALSE)
  }
  list(
    rows = tibble::tibble(
      chemical_id = ids,
      dtxsid = review$accepted_dtxsid,
      consensus_dtxsid = as.character(rs$consensus_dtxsid),
      identity_status = review$identity_status,
      identity_blockers = review$identity_blockers
    ),
    pending = res$pending,
    done = res$done,
    secs = secs
  )
}

# Compare concert's accepted DTXSIDs with v9.7.0 source_chemical.
chem_agreement <- function(concert, ref_chemical) {
  rows <- concert$rows
  if (anyDuplicated(ref_chemical$chemical_id) || !all(rows$chemical_id %in% ref_chemical$chemical_id)) {
    stop("chem_agreement: v9.7.0 source_chemical must have exactly one row per chemical_id", call. = FALSE)
  }
  ref <- ref_chemical[match(rows$chemical_id, ref_chemical$chemical_id), ]
  v97 <- blank_to_na(ref$dtxsid)
  got <- rows$dtxsid
  class <- ifelse(is.na(v97) & is.na(got), "none",
           ifelse(is.na(v97), "concert_only",
           ifelse(is.na(got), "pending",
           ifelse(got == v97, "agree", "accepted_differs"))))
  detail <- tibble::tibble(
    chemical_id = rows$chemical_id, raw_name = ref$raw_name, raw_casrn = ref$raw_casrn,
    v97_dtxsid = v97, v97_quality = ref$quality, concert_dtxsid = got,
    concert_candidate = rows$consensus_dtxsid, identity_blockers = rows$identity_blockers,
    class = class
  )
  counts <- table(factor(class, c("agree", "accepted_differs", "pending", "concert_only", "none")))
  summary <- data.frame(as.list(counts), chemicals = nrow(detail),
                        pending_rows = NROW(concert$pending), concert_secs = round(concert$secs, 1))
  list(summary = summary, detail = detail[order(detail$class, detail$raw_name), ])
}

write_chem_report <- function(agreement, path) {
  dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
  summary_path <- sub("[.]csv$", "_summary.csv", path)
  utils::write.csv(agreement$detail, path, row.names = FALSE, na = "")
  utils::write.csv(agreement$summary, summary_path, row.names = FALSE)
  c(path, summary_path)
}

# concert must never accept a DTXSID that overturns the v9.7.0 seed. Pending
# rows are reported, not fatal: v9.7.0 main also drops rows without a DTXSID.
assert_chem_agreement <- function(agreement) {
  s <- agreement$summary
  if (s$accepted_differs > 0) {
    stop("concert accepted ", s$accepted_differs, " DTXSIDs that differ from v9.7.0. ",
         "See the agreement report.", call. = FALSE)
  }
  s
}
