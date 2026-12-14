# targets pilot: rebuild source_rsl without a database, compare it with the
# v9.7.0 release, and resolve its chemicals with concert. See pipeline/README.md.
library(targets)

# toxval.config() requires these to be non-empty; nothing here connects to a
# database. Database credentials are removed so any runQuery() call fails.
Sys.setenv(toxval.db = "no-database", source.db = "no-database", datapath = "release/inputs/")
Sys.unsetenv(c("db_user", "db_pass", "db_server", "db_port"))

tar_option_set(packages = "magrittr")

# Only the package files the pilot needs: the package itself cannot be loaded
# here without RMySQL and the other database/web Imports.
tar_source(c(
  file.path("R", c(
    "printCurrentFunction.R", "toxval.config.R", "fix.casrn.R",
    "import_rsl_source.R", "toxval.source.import.dedup.R", "source_hash_vectorized.R",
    "fix.non_ascii.v2.R", "source_set_defaults.R", "source_prep_and_load.R"
  )),
  "pipeline/R"
))

list(
  # Public v9.7.0 release files (Zenodo record 17088058), fetched into release/
  tar_target(dump_file, "release/res_toxval_source_v97_0.sql.gz", format = "file"),
  tar_target(inputs_zip, "release/GitHub Input Files.zip", format = "file"),

  # Reference: v9.7.0 tables read straight from the dump
  tar_target(ref_tables, {
    t <- read_dump_tables(dump_file, c("source_rsl", "chemical_source_index", "source_chemical"))
    # keep only RSL's chemicals; the full table is ~500k rows
    t$source_chemical$data <- t$source_chemical$data[t$source_chemical$data$source %in% "RSL", ]
    t
  }),
  tar_target(ref_schema, ref_tables$source_rsl$schema),
  tar_target(ref_source_rsl, ref_tables$source_rsl$data, format = "parquet"),
  tar_target(rsl_chem_prefix, {
    idx <- ref_tables$chemical_source_index$data
    idx$chemprefix[idx$source == "RSL"]
  }),

  # Rebuild
  tar_target(
    rsl_files,
    extract_inputs(inputs_zip, "rsl/rsl_files/rsl_.*_nov_2023[.]xlsx$", "release/inputs"),
    format = "file"
  ),
  tar_target(rsl_raw, read_rsl_source(input_dir(rsl_files))),
  tar_target(
    rsl_stage,
    stage_prepare(rsl_raw, source = "RSL",
                  text_cols = ref_schema$field[grepl("varchar|text", ref_schema$type)],
                  chem_prefix = rsl_chem_prefix),
    format = "parquet"
  ),

  # Parity with v9.7.0
  tar_target(rsl_parity, hash_parity(rsl_stage, ref_source_rsl)),
  tar_target(rsl_parity_report,
             write_parity_report(rsl_parity, "release/output/rsl_parity_unmatched.csv"),
             format = "file"),
  tar_target(rsl_parity_check, assert_parity(rsl_parity)),

  # Chemical identity: concert seeded with the v9.7.0 DTXSIDs. Needs network
  # access and a CompTox API key; lookups are cached in release/concert/rsl/cache.
  tar_target(ref_rsl_chemical,
             ref_tables$source_chemical$data[ref_tables$source_chemical$data$chemical_id %in%
                                               ref_source_rsl$chemical_id, ],
             format = "parquet"),
  # checked every run; rsl_concert reruns only when the version string changes
  tar_target(concert_version, as.character(utils::packageVersion("concert")),
             cue = tar_cue(mode = "always")),
  tar_target(rsl_concert_input,
             write_concert_input(rsl_stage, ref_rsl_chemical, "RSL", "release/concert/rsl_input.csv"),
             format = "file"),
  tar_target(rsl_decisions, "pipeline/curation/rsl/decisions.R", format = "file"),
  tar_target(rsl_concert, {
    concert_version  # rerun when concert is upgraded
    run_concert(rsl_decisions, rsl_concert_input, out_dir = "release/concert/rsl")
  }),
  tar_target(rsl_chem_agreement, chem_agreement(rsl_concert, ref_rsl_chemical)),
  tar_target(rsl_chem_report,
             write_chem_report(rsl_chem_agreement, "release/output/rsl_concert_agreement.csv"),
             format = "file"),
  tar_target(rsl_chem_check, assert_chem_agreement(rsl_chem_agreement))
)
