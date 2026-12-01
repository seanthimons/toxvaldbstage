# targets pilot: RSL without a database

This pilot rebuilds the RSL stage table (`source_rsl`) with
[targets](https://docs.ropensci.org/targets/) and no MySQL connection. It then
compares the rebuilt table with the v9.7.0 release by `source_hash`.

The package's own import path (`import_rsl_source()` →
`source_prep_and_load()`) behaves as before. Two of its pieces were split out
so the pilot can call them: `read_rsl_source()`, the RSL-specific reading and
transforms, and `source_fix_encoding()`, the UTF-8 loop. It also replaces the three database calls in
`source_prep_and_load()`, as described in `pipeline/R/stage.R`.

## Inputs

Everything comes from the public v9.7.0 release,
[Zenodo record 17088058](https://zenodo.org/records/17088058). That release is
a single 8.2 GB zip; the pilot needs two members from it, fetched with HTTP
range requests into the gitignored `release/` folder:

```sh
U="https://zenodo.org/records/17088058/files/ToxValDB%20v97_0%20Release.zip?download=1"
python3 -I pipeline/fetch/remote_zip.py "$U" list
python3 -I pipeline/fetch/parallel_member.py "$U" \
  "Data MySQL Dump File/res_toxval_source_v97_0.sql.gz" release/res_toxval_source_v97_0.sql.gz
python3 -I pipeline/fetch/parallel_member.py "$U" \
  "GitHub Input Files.zip" "release/GitHub Input Files.zip"
```

Zenodo serves about 0.3 MB/s per connection, so `parallel_member.py` uses 16
connections and checks the CRC-32 recorded in the zip.

## Run

```r
targets::tar_make()
targets::tar_read(rsl_parity)$summary
```

You need R with `targets`, `arrow`, `digest`, `dplyr`, `tidyr`, `stringr`,
`stringi`, `readxl` and `magrittr`. The package is not loaded: its database
Imports (RMySQL and others) are not needed, so `_targets.R` sources only the R
files the pilot uses.

| Target | What it is |
|---|---|
| `ref_source_rsl` | v9.7.0 `source_rsl`, read from the SQL dump by `pipeline/R/dump.R` (no MySQL) |
| `rsl_files` | the three `rsl_*_nov_2023.xlsx` inputs extracted from the release |
| `rsl_stage` | rebuilt `source_rsl` with `chemical_id` and `source_hash` |
| `rsl_parity` | counts, plus unmatched rows paired by name/casrn/type/subtype/units with the hashed fields that differ |
| `rsl_parity_report` | `release/output/rsl_parity_unmatched.csv` and `_summary.csv` |
| `rsl_parity_check` | fails unless every hash and `chemical_id` matches |

Parser tests: `testthat::test_file("pipeline/tests/test-dump.R")`.

## Result

First full run (2026-11-30, R 4.6.1 on Linux):

| | Rows |
|---|---|
| Rebuilt `source_rsl` | 9,858 |
| v9.7.0 `source_rsl` | 9,858 |
| `source_hash` matched | 9,858 |
| Only in rebuild / only in v9.7.0 | 0 / 0 |
| `chemical_id` mismatches | 0 |

All 42 columns that both tables share also have identical values in every
row. Six columns appear only in v9.7.0, and all of them are set at load time,
not computed from the source data:

- `create_time` and `created_by` are set by `toxval_source.hash.and.load()`.
- `source_id`, `qc_flags`, `qc_notes` and `version` are filled in by the
  database on insert.

A clean run takes about 35 s, most of it reading the dump.
