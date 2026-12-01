# targets pilot: rebuild source_rsl without a database and compare it with the
# v9.7.0 release. See pipeline/README.md.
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
  tar_target(ref_tables, read_dump_tables(dump_file, c("source_rsl", "chemical_source_index"))),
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
  tar_target(rsl_parity_check, assert_parity(rsl_parity))
)
