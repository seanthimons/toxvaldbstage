# Read tables out of a mysqldump (.sql.gz) without a MySQL server.
#
# Expects the format of the ToxValDB release dumps: one row per
# `INSERT INTO \`table\` VALUES (...);` line, strings in single quotes with
# MySQL backslash escapes, NULL for missing values. Every value is returned as
# character (NULL -> NA); callers convert types using dump_table_schema().

dump_insert_prefix <- function(table) {
  paste0("INSERT INTO `", table, "` VALUES (")
}

# Split one VALUES body (without the surrounding parentheses) into raw tokens.
dump_tokenize <- function(body) {
  pattern <- "'(?:[^'\\\\]|\\\\.)*'|[^,']+"
  tokens <- stringi::stri_extract_all_regex(body, pattern, omit_no_match = TRUE)
  # Every character must belong to a token or a separating comma
  rebuilt <- vapply(tokens, paste, character(1), collapse = ",")
  bad <- which(rebuilt != body)
  if (length(bad)) {
    stop("dump_tokenize: could not split ", length(bad), " row(s), first: ",
         substr(body[bad[1]], 1, 200), call. = FALSE)
  }
  tokens
}

# Turn raw tokens into values: unquote and unescape strings, NULL -> NA.
dump_unescape <- function(tokens) {
  out <- tokens
  out[tokens == "NULL"] <- NA_character_
  quoted <- !is.na(tokens) & startsWith(tokens, "'")
  x <- substr(tokens[quoted], 2, nchar(tokens[quoted]) - 1)
  # Protect escaped backslashes first so "\\\\n" stays a backslash plus "n"
  x <- gsub("\\\\", "\001", x, fixed = TRUE)
  if (any(grepl("\\0", x, fixed = TRUE))) {
    stop("dump_unescape: NUL byte (\\0) in a value; R strings cannot hold it", call. = FALSE)
  }
  map <- c("\\'" = "'", "\\\"" = "\"", "\\b" = "\b", "\\n" = "\n",
           "\\r" = "\r", "\\t" = "\t", "\\Z" = "\032")
  for (esc in names(map)) x <- gsub(esc, map[[esc]], x, fixed = TRUE)
  if (any(grepl("\\", x, fixed = TRUE))) {
    stop("dump_unescape: unknown escape sequence in a value", call. = FALSE)
  }
  out[quoted] <- gsub("\001", "\\", x, fixed = TRUE)
  out
}

# Parse the column list of a CREATE TABLE block into (field, type).
dump_parse_schema <- function(lines) {
  cols <- stringi::stri_match_first_regex(lines, "^\\s*`([^`]+)`\\s+([a-z]+(?:\\([^)]*\\))?)")
  cols <- cols[!is.na(cols[, 1]), , drop = FALSE]
  data.frame(field = cols[, 2], type = cols[, 3], stringsAsFactors = FALSE)
}

# Read several tables in one pass. Returns a named list; each element is
# list(schema = data.frame(field, type), data = tibble of character columns).
read_dump_tables <- function(dump_gz, tables, chunk = 50000L) {
  con <- gzfile(dump_gz, open = "r", encoding = "UTF-8")
  on.exit(close(con))
  prefixes <- vapply(tables, dump_insert_prefix, character(1))
  creates <- paste0("CREATE TABLE `", tables, "` (")
  schema_lines <- setNames(vector("list", length(tables)), tables)
  rows <- setNames(vector("list", length(tables)), tables)
  in_create <- NA_character_  # table whose CREATE block continues into the next chunk
  repeat {
    lines <- readLines(con, n = chunk, warn = FALSE)
    if (!length(lines)) break
    closers <- which(startsWith(lines, ")"))
    if (!is.na(in_create)) {
      end <- closers[1]
      last <- if (is.na(end)) length(lines) else end - 1
      schema_lines[[in_create]] <- c(schema_lines[[in_create]], lines[seq_len(last)])
      if (!is.na(end)) in_create <- NA_character_
    }
    for (i in which(lines %in% creates)) {
      t <- tables[match(lines[i], creates)]
      end <- closers[closers > i][1]
      last <- if (is.na(end)) length(lines) else end - 1
      schema_lines[[t]] <- if (last > i) lines[(i + 1):last] else character()
      if (is.na(end)) in_create <- t
    }
    for (t in tables) {
      hit <- lines[startsWith(lines, prefixes[[t]])]
      if (length(hit)) rows[[t]] <- c(rows[[t]], hit)
    }
  }
  out <- lapply(tables, function(t) {
    if (is.null(schema_lines[[t]])) stop("read_dump_tables: no CREATE TABLE for ", t, call. = FALSE)
    schema <- dump_parse_schema(schema_lines[[t]])
    body <- substring(rows[[t]], nchar(prefixes[[t]]) + 1)
    if (!all(endsWith(body, ");"))) stop("read_dump_tables: unterminated INSERT in ", t, call. = FALSE)
    body <- substr(body, 1, nchar(body) - 2)
    tokens <- if (length(body)) dump_tokenize(body) else list()
    n <- lengths(tokens)
    if (any(n != nrow(schema))) {
      stop("read_dump_tables: ", sum(n != nrow(schema)), " row(s) of ", t, " have ",
           paste(unique(n[n != nrow(schema)]), collapse = "/"), " fields; schema has ",
           nrow(schema), call. = FALSE)
    }
    values <- dump_unescape(unlist(tokens, use.names = FALSE))
    m <- matrix(values, ncol = nrow(schema), byrow = TRUE,
                dimnames = list(NULL, schema$field))
    list(schema = schema, data = tibble::as_tibble(m))
  })
  setNames(out, tables)
}
