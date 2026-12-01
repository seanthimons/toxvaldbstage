# Run with: testthat::test_file("pipeline/tests/test-dump.R")
source(file.path(testthat::test_path(), "..", "R", "dump.R"))

test_that("tokenizer keeps commas and escaped quotes inside strings", {
  body <- "1,'a, b','it\\'s','say \\\"hi\\\"',NULL,0.0003000000000000000,''"
  tok <- dump_tokenize(body)[[1]]
  expect_length(tok, 7)
  expect_equal(dump_unescape(tok),
               c("1", "a, b", "it's", "say \"hi\"", NA, "0.0003000000000000000", ""))
})

test_that("escaped backslash is not read as the start of another escape", {
  tok <- dump_tokenize("'C:\\\\new','tab\\there'")[[1]]
  expect_equal(dump_unescape(tok), c("C:\\new", "tab\there"))
  # an escaped backslash followed by 0 is not a NUL byte
  expect_equal(dump_unescape(dump_tokenize("'v\\\\0'")[[1]]), "v\\0")
  expect_error(dump_unescape("'nul\\0'"), "NUL byte")
})

test_that("unknown escapes and unsplittable rows stop", {
  expect_error(dump_unescape("'bad \\q'"), "unknown escape")
  expect_error(dump_tokenize("'unterminated,1"), "could not split")
})

test_that("read_dump_tables reads schema and rows, and checks field counts", {
  path <- tempfile(fileext = ".sql.gz")
  con <- gzfile(path, "w")
  writeLines(c(
    "CREATE TABLE `t1` (",
    "  `id` int NOT NULL AUTO_INCREMENT,",
    "  `name` text CHARACTER SET utf8mb3,",
    "  `val` decimal(39,19) DEFAULT NULL,",
    "  PRIMARY KEY (`id`)",
    ") ENGINE=InnoDB;",
    "INSERT INTO `t1` VALUES (1,'O\\'Brien, J.',1.5000000000000000000);",
    "INSERT INTO `t1` VALUES (2,NULL,NULL);",
    "INSERT INTO `t2` VALUES (9);"
  ), con)
  close(con)
  # chunk = 2 forces the CREATE block to cross a chunk boundary
  out <- read_dump_tables(path, "t1", chunk = 2L)$t1
  expect_equal(out$schema$field, c("id", "name", "val"))
  expect_equal(out$schema$type, c("int", "text", "decimal(39,19)"))
  expect_equal(out$data$name, c("O'Brien, J.", NA))
  expect_equal(nrow(out$data), 2)

  bad <- tempfile(fileext = ".sql.gz")
  con <- gzfile(bad, "w")
  writeLines(c("CREATE TABLE `t1` (", "  `id` int,", ") ENGINE=InnoDB;",
               "INSERT INTO `t1` VALUES (1,2);"), con)
  close(con)
  expect_error(read_dump_tables(bad, "t1"), "have 2 fields")
})
