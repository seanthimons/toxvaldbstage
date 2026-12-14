# Design notes: a targets build for ToxValDB

Status as of 2026-12-13, branch `feat/targets-pilot`. `pipeline/README.md`
covers how to run the pilot and its results. This file covers where the work
is going, the decisions that are still open, and how to pick it up on another
machine.

## Goal

ToxValDB today is built by running import scripts by hand against a MySQL
server. Chemical identity comes from a separate hand-curation step in DSSTox.
None of that can be rebuilt from scratch by someone else. The aim is a build
that:

- runs as a [targets](https://docs.ropensci.org/targets/) pipeline, so each
  step reruns only when its inputs change;
- needs no database server. Tables are parquet files, and DuckDB can read them
  when SQL is needed;
- resolves chemicals with [concert](https://github.com/seanthimons/concert)
  instead of DSSTox hand curation, with every curator decision kept in a
  tracked file;
- can be checked against a published release, row by row.

## What the pilot shows (RSL)

- **Stage tables can be rebuilt without MySQL.** `pipeline/R/dump.R` reads
  tables straight from the v9.7.0 SQL dump. The rebuilt `source_rsl` matches
  v9.7.0 on all 9,858 `source_hash` values and every `chemical_id`.
- **The package's import code can be reused.** Two pieces were split out of
  existing functions (`read_rsl_source()`, `source_fix_encoding()`), and the
  database calls in `source_prep_and_load()` are replaced in
  `pipeline/R/stage.R`. The package's own import path still works.
- **concert can stand in for DSSTox curation if it is seeded.** Each chemical
  carries its v9.7.0 DTXSID as `source_dtxsid` evidence. concert accepted 845
  of them, accepted no different DTXSIDs, and sent 58 to review.
- **Unseeded, concert disagrees with v9.7.0 on 23 chemicals,** and v9.7.0 is
  right in at least 18 of them. See "Known concert issues" below.

## Architecture

```
source registry ──► per-source stage targets (raw → stage table, source_hash, chemical_id)
                                │
                                ▼
                  concert input (one row per chemical_id: name, casrn, source, source_dtxsid)
                                │
        decisions.R (tracked) ──┤
                                ▼
                  concert run ──► mapping (chemical_id → DTXSID), pending.csv, run_lock.json
                                │
                                ▼
                  stage_to_main join ──► toxval tables (parquet), parity checks per step
```

Notes:

- **concert is the curation boundary.** It replaces `chem.check`,
  `export_chemicals_to_curate`, the DSSTox round trip and the hand-filled
  `source_chemical.dtxsid`. Curator decisions are made in `decisions.R`
  (`review_picks`, `row_flags`, `multi_analyte_resolutions`), not in a
  database.
- **`chemical_id` is the join key.** It is the stage prefix plus xxhash64 of
  the raw CAS and name, as the current code computes it. Each concert input row
  is one `chemical_id`, so the mapping joins back without guessing.
- **The stage hash stays.** Keep `ToxValhc_` + md5 over the sorted hashing
  columns for `source_hash`, not concert's own SHA-256 row ids. That is what
  makes the release comparisons possible.
- **Main loses its "drop null DTXSID" step.** It becomes a join against the
  concert mapping. Chemicals left pending are reported, not silently dropped
  (see the open decisions).

## Lessons carried over from the tyson treatment pilot

That project already uses concert with targets. What it taught us:

- Track `decisions.R` and the identity ledger as `format = "file"` targets, so
  a curator edit reruns only what depends on it.
- Rebuild the concert input from the stage tables on every run. Do not append
  to it by hand.
- Seed from the last good release. Seeding turns silent wrong accepts into
  review rows.
- Treat a lookup failure as a hard stop. concert reuses a cache that holds the
  failed lookups, so `run_concert()` stops and says to delete the cache.

## Open decisions

1. **Pending policy.** When concert leaves a chemical pending, should main
   drop its records and report them (the current DSSTox behaviour), or should
   the build fail until a curator decides?
2. **One concert run or one per source.** A single combined input means one
   decisions file and one review queue. A run per source keeps reviews small
   but needs a shared cache. The tyson pilot uses one run.
3. **`accept_suggestions`.** It is safe only with the seed (no wrong accepts
   seeded, 12 of 23 wrong accepts unseeded). Keep it `TRUE` only while every
   source is seeded, or turn it off for new sources that have no prior DTXSID.
4. **TPH fractions.** v9.7.0 maps all five total petroleum hydrocarbon
   fractions to one generic record, DTXSID30891529. Decide whether that is
   right or whether each fraction needs its own identity.
5. **Pinning main.** The main repo (toxvaldbmain) needs to be pinned to the
   commit that built v9.7.0 before its parity checks mean anything.

## Known concert issues

concert's cleaning step drops qualifiers that change the substance. In 0.7.1,
`strip_terminal_enclosures` removes "(alpha)", "(gamma)", "(technical
mixture)", "(THNA isomer)" and "(THNP isomer)". `strip_quality_adjectives` turns
"Hexachlorocyclohexane, Technical" into "Hexachlorocyclohexane". The
shortened name then finds a different record than the CAS number, and concert
takes the name hit. These are the six cases from the unseeded RSL run, rerun
alone on 2026-12-13 with the template defaults:

| Input name | CAS | CAS lookup (= v9.7.0) | Accepted by concert |
|---|---|---|---|
| Chlordane (alpha) | 5103-71-9 | DTXSID6038326 | DTXSID7020267 |
| Chlordane (gamma) | 5103-74-2 | DTXSID4038346 | DTXSID7020267 |
| Chlordane (technical mixture) | 12789-03-6 | DTXSID5023954 | DTXSID7020267 |
| Styrene-Acrylonitrile (SAN) Trimer (THNA isomer) | 57964-39-3 | DTXSID2057576 | DTXSID8032093 |
| Styrene-Acrylonitrile (SAN) Trimer (THNP isomer) | 57964-40-6 | DTXSID90872319 | DTXSID8032093 |
| Hexachlorocyclohexane, Technical | 608-73-1 | DTXSID7020687 | DTXSID80891695 |

Filed as [seanthimons/concert#209](https://github.com/seanthimons/concert/issues/209)
(related to the closed concert#73, which covers isotope and congener qualifiers). The seed hides the problem for RSL,
but sources without a seed would be hit.

## Next steps

1. Work the 58 pending RSL chemicals into `pipeline/curation/rsl/decisions.R`.
   Most are name-vs-CAS identity conflicts.
2. Add the concert identity ledger as a tracked target.
3. Add more sources. The plan is `tar_map()` over a source registry, feeding
   one combined concert input.
4. Start the main side: pin toxvaldbmain, build `stage_to_main` for RSL, and
   compare it with the v9.7.0 `toxval` rows.
5. Make the unseeded comparison a reproducible target, or a script under
   `pipeline/`, rather than a one-off.
6. Tag a baseline once RSL is complete from start to finish.

## Resume on another machine

The tracked code is all on GitHub. The release data (about 1.5 GB in
`release/`) and the `_targets/` store are gitignored, so they have to be
fetched again or copied over.

1. **Clone the fork and check out the branch.**

   ```sh
   git clone https://github.com/seanthimons/toxvaldbstage.git
   cd toxvaldbstage
   git checkout feat/targets-pilot
   ```

2. **R packages.** R 4.6 was used. Install from CRAN: `targets`, `arrow`,
   `digest`, `dplyr`, `tidyr`, `stringr`, `stringi`, `readxl`, `magrittr`,
   `testthat`. Install from GitHub: concert (0.7.1 or later) and ComptoxR
   (4.0.8 or later):

   ```r
   install.packages("pak")
   pak::pak(c("seanthimons/ComptoxR", "seanthimons/concert@v0.7.1"))
   ```

   Run R from the repo root, not from a directory with its own renv.

3. **CompTox API key.** Set `ctx_api_key` in the environment, for example
   in `~/.Renviron`. Never commit it. Without it, only the parity targets run:
   `targets::tar_make(rsl_parity_check)`.

4. **Release data.** Either copy `release/` from a machine that already has
   it, or fetch the two members again (Python 3, about 10 minutes):

   ```sh
   U="https://zenodo.org/records/17088058/files/ToxValDB%20v97_0%20Release.zip?download=1"
   python3 -I pipeline/fetch/parallel_member.py "$U" \
     "Data MySQL Dump File/res_toxval_source_v97_0.sql.gz" release/res_toxval_source_v97_0.sql.gz
   python3 -I pipeline/fetch/parallel_member.py "$U" \
     "GitHub Input Files.zip" "release/GitHub Input Files.zip"
   ```

   Copying `release/concert/rsl/cache` as well saves about two minutes of
   CompTox lookups.

5. **Build and check.**

   ```r
   testthat::test_file("pipeline/tests/test-dump.R")  # 12 passing
   targets::tar_make()                               # ~3 min from clean
   targets::tar_read(rsl_parity)$summary             # 9,858 matched, 0 unmatched
   targets::tar_read(rsl_chem_agreement)$summary     # 845 / 0 / 58 / 2 / 10
   ```

   If the concert counts change, check `concert_version` first. A newer concert
   reruns `rsl_concert` and may move rows between agree and pending.
