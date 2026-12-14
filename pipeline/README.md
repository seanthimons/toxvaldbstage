# targets pilot: RSL without a database

This pilot rebuilds the RSL stage table (`source_rsl`) with
[targets](https://docs.ropensci.org/targets/) and no MySQL connection. It then
compares the rebuilt table with the v9.7.0 release by `source_hash`. Then it
resolves RSL's chemicals with [concert](https://github.com/seanthimons/concert),
which takes the place of the hand DSSTox curation step, and compares the
DTXSIDs with v9.7.0.

[DESIGN.md](DESIGN.md) covers the planned architecture, the decisions that are
still open, the next steps, and how to resume this work on another machine.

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
`stringi`, `readxl`, `magrittr` and `concert` (0.7.1 or later). The package is not loaded: its database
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
| `ref_rsl_chemical` | v9.7.0 `source_chemical` rows for RSL (raw name/CAS, curated `dtxsid`) |
| `rsl_concert_input` | `release/concert/rsl_input.csv`: one row per `chemical_id`, with the v9.7.0 DTXSID as `source_dtxsid` |
| `rsl_decisions` | `pipeline/curation/rsl/decisions.R`, the concert decisions file (tracked) |
| `rsl_concert` | one `concert::curate_iterate()` run; accepted DTXSID and blockers per `chemical_id` |
| `rsl_chem_agreement` | each chemical classed against v9.7.0, with counts and runtime |
| `rsl_chem_report` | `release/output/rsl_concert_agreement.csv` and `_summary.csv`; concert's own `pending.csv` is in `release/concert/rsl/` |
| `rsl_chem_check` | fails if concert accepted a DTXSID that differs from the v9.7.0 one |

The concert targets need network access and a CompTox API key (`ctx_api_key`
in the environment). Lookups are cached in `release/concert/rsl/cache`.
`rsl_concert` stops if any lookup failed, because concert would otherwise
reuse a cache holding the failed lookups; delete that cache folder and rerun.
Without network access, `targets::tar_make(rsl_parity_check)` still runs the
hash parity check.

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

The parity targets take about 35 s from clean, most of it reading the dump.

## Chemical identity with concert

concert gets each RSL chemical's raw name and CAS, plus the v9.7.0 DTXSID as
`source_dtxsid` evidence. It checks each seeded DTXSID against its own name and
CAS lookups. It accepts the DTXSID when the lookups support it, and sends the
row to review (`pending.csv`) when they do not. It never takes the seed on
trust.

First run (2026-12-01, concert 0.7.1, ComptoxR 4.0.9):

| 915 RSL chemicals | Count |
|---|---|
| Accepted, same DTXSID as v9.7.0 | 845 |
| Accepted, different DTXSID from v9.7.0 | 0 |
| Pending review; v9.7.0 has a DTXSID | 58 |
| Resolved by concert; v9.7.0 has none (JP-8, organic chloramines) | 2 |
| No DTXSID from either (mixtures and groups) | 10 |

concert took 130 s with an empty cache and 5 s with a warm one. A full clean
run of the pipeline takes about 3 minutes.

The 58 pending chemicals are curator work. Record decisions as `review_picks`,
`row_flags` or `multi_analyte_resolutions` in `pipeline/curation/rsl/decisions.R`.
Most are cases where the name and the CAS number lead to different CompTox
records.

### Without the seed

A one-off run on the same input without `source_dtxsid` (not a target) shows
what the seed does:

| | Blind | Seeded |
|---|---|---|
| Same DTXSID as v9.7.0 | 852 | 845 |
| Accepted a different DTXSID | 23 | 0 |
| Unresolved or pending | 28 | 58 |

Of the 23 blind disagreements:

- 18 have a real CAS number. In all 18, v9.7.0's DTXSID is the one the CAS
  lookup returns, and concert took the name hit instead.
- 12 were accepted only because `accept_suggestions = TRUE`.
- 6 were auto-resolved after concert's cleaning dropped a qualifier that
  changes the substance. For example, "Chlordane (alpha)", "(gamma)" and
  "(technical mixture)" all became "Chlordane".
- 5 are the total petroleum hydrocarbon fractions. v9.7.0 maps all five to one
  generic TPH record.

Without a seed, `accept_suggestions = TRUE` is not safe for ToxValDB. With the
seed it caused no wrong accepts.

