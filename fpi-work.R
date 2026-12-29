library(rvest)
library(dplyr)
library(tidyr)
library(stringr)
library(purrr)
library(tibble)
library(lubridate)
library(DBI)

# ==============================================================================
# 1. Parsing data
# ==============================================================================
parse_nsdl_num <- function(x) {
  x_clean <- str_trim(as.character(x))
  is_neg  <- str_detect(x_clean, "^\\(.*\\)$")
  
  num_val <- x_clean |>
    str_remove_all("[(),*₹]") |>
    str_replace_all("^[—–-]+$", "") |>
    na_if("") |>
    suppressWarnings(as.numeric())
  
  ifelse(is_neg & !is.na(num_val), -num_val, num_val)
}

row_sum_na_safe <- function(df, cols) {
  n <- nrow(df)
  if (n == 0) return(numeric(0))
  if (length(cols) == 0) return(rep(NA_real_, n))
  
  num_cols <- lapply(df[, cols, drop = FALSE], function(col) {
    if (is.numeric(col)) as.numeric(col) else parse_nsdl_num(col)
  })
  mat <- do.call(cbind, num_cols)
  storage.mode(mat) <- "numeric"
  
  all_na <- rowSums(!is.na(mat)) == 0
  sums   <- rowSums(mat, na.rm = TRUE)
  ifelse(all_na, NA_real_, sums)
}

extract_period_anchor <- function(file_path) {
  fname <- basename(file_path)
  
  # Match patterns like NDSL_Aug24
  m1 <- str_match(
    fname,
    regex("^NSDL_([A-Za-z]{3})(\\d{2})(?:\\.[A-Za-z0-9]+)?$", ignore_case = TRUE)
  )
  if (!is.na(m1[1, 1])) {
    d <- suppressWarnings(
      as.Date(paste("15", str_to_title(m1[1, 2]), paste0("20", m1[1, 3])), format = "%d %b %Y")
    )
    if (!is.na(d)) return(d)
  } 
  
  # Match patterns for date like YYYY-MM-DD or YYYY_MM_DD
  m2 <- str_match(fname, "(\\d{4})[-_](\\d{2})[-_](\\d{2})")
  if (!is.na(m2[1, 1])) {
    d <- suppressWarnings(as.Date(paste(m2[1, 2], m2[1, 3], m2[1, 4], sep = "-")))
    if (!is.na(d)) return(d)
  }
  
  stop(paste("Could not infer date from filename:", fname))
}

parse_fortnightly_html <- function(file_path,
                                   header_rows = 1:4,
                                   inr_block_nums = c(auc_1 = 1L, net_1 = 3L, net_2 = 5L, auc_2 = 7L)) {
  anchor_date <- extract_period_anchor(file_path)
  yr          <- year(anchor_date)
  mo          <- month(anchor_date)
  mon_lbl     <- format(anchor_date, "%b")
  
  mid_date <- as.Date(sprintf("%04d-%02d-15", yr, mo))
  eom_date <- ceiling_date(as.Date(sprintf("%04d-%02d-01", yr, mo)), "month") - days(1)
  eom_day  <- day(eom_date)
  
  page    <- read_html(file_path)
  tables  <- html_table(page, fill = TRUE)
  raw_tbl <- tables[[1]] |> mutate(across(everything(), as.character))
  
  sectors_num <- raw_tbl[(max(header_rows) + 1):nrow(raw_tbl), , drop = FALSE] |>
    rename(
      serial_no    = 1,
      sector_clean = 2
    ) |>
    mutate(
      serial_no    = str_trim(serial_no),
      sector_clean = str_squish(sector_clean)
    ) |>
    filter(
      !is.na(sector_clean),
      sector_clean != "",
      !str_detect(str_to_lower(sector_clean), "grand total|^total$|footnote|note:")
    )
  
  data_cols <- names(sectors_num)[3:ncol(sectors_num)]
  sectors_num <- sectors_num |>
    mutate(across(all_of(data_cols), parse_nsdl_num))
  
  block_starts <- seq(1, length(data_cols) - 11, by = 12)
  
  get_slice <- function(b_num) {
    s_idx <- block_starts[b_num]
    list(
      eq_col    = data_cols[s_idx],
      dt_cols   = data_cols[(s_idx + 1):(s_idx + 3)],
      hy_col    = data_cols[s_idx + 4],
      mf_cols   = data_cols[(s_idx + 5):(s_idx + 9)],
      af_col    = data_cols[s_idx + 10],
      total_col = data_cols[s_idx + 11]
    )
  }
  
  broad_cats <- c("Equity", "Debt", "Hybrid", "Mutual Funds", "AIFs")
  
  net_specs <- tibble::tribble(
    ~block_num,                ~period_label,                                ~effective_date,
    inr_block_nums[["net_1"]], sprintf("Net Inv %s 1-15", mon_lbl),           mid_date,
    inr_block_nums[["net_2"]], sprintf("Net Inv %s 16-%d", mon_lbl, eom_day), eom_date
  )
  
  net_df <- purrr::pmap_dfr(net_specs, function(block_num, period_label, effective_date) {
    sl <- get_slice(block_num)
    tibble::tibble(
      effective_date = as.Date(effective_date),
      period_label   = period_label,
      metric_type    = "Net Investment",
      currency       = "INR",
      sector         = sectors_num$sector_clean,
      Equity         = row_sum_na_safe(sectors_num, sl$eq_col),
      Debt           = row_sum_na_safe(sectors_num, sl$dt_cols),
      Hybrid         = row_sum_na_safe(sectors_num, sl$hy_col),
      `Mutual Funds` = row_sum_na_safe(sectors_num, sl$mf_cols),
      AIFs           = row_sum_na_safe(sectors_num, sl$af_col),
      source_file    = basename(file_path)
    ) |>
      pivot_longer(
        cols      = all_of(broad_cats),
        names_to  = "asset_category",
        values_to = "amount_inr"
      )
  })
  
  auc_specs <- tibble::tribble(
    ~block_num,                ~period_label,                               ~effective_date,
    inr_block_nums[["auc_1"]], sprintf("AUC as on %s 15", mon_lbl),           mid_date,
    inr_block_nums[["auc_2"]], sprintf("AUC as on %s %d", mon_lbl, eom_day),  eom_date
  )
  
  auc_df <- purrr::pmap_dfr(auc_specs, function(block_num, period_label, effective_date) {
    sl <- get_slice(block_num)
    tibble::tibble(
      effective_date = as.Date(effective_date),
      period_label   = period_label,
      metric_type    = "AUC",
      currency       = "INR",
      sector         = sectors_num$sector_clean,
      asset_category = "Total",
      amount_inr     = row_sum_na_safe(sectors_num, sl$total_col),
      source_file    = basename(file_path)
    )
  })
  
  bind_rows(net_df, auc_df)
}

# ==============================================================================
# 2. Loading files from the folder 
# ==============================================================================


all_files <- list.files(
  path        = "data/raw",
  pattern     = "^NSDL_[A-Za-z]{3}\\d{2}\\.html?$",
  full.names  = TRUE,
  ignore.case = TRUE
)

m <- str_match(
  basename(all_files),
  regex("^NSDL_([A-Za-z]{3})(\\d{2})(?:\\.[A-Za-z0-9]+)?$", ignore_case = TRUE)
)

slot_labels  <- paste(str_to_title(m[, 2]), m[, 3], sep = "_")
sample_files <- stats::setNames(all_files, slot_labels)

cat("Loaded", length(sample_files), "files:\n")
print(names(sample_files))
stopifnot(length(sample_files) > 0)

missing_files <- sample_files[!file.exists(sample_files)]
if (length(missing_files) > 0) {
  stop(
    "These sample file paths were not found:\n",
    paste(" -", names(missing_files), "->", missing_files, collapse = "\n")
  )
}

safe_parse <- purrr::safely(parse_fortnightly_html)

parsed_samples <- purrr::imap(sample_files, function(path, tag) {
  res <- safe_parse(path)
  list(tag = tag, path = path, result = res$result, error = res$error)
})

for (item in parsed_samples) {
  if (!is.null(item$error)) {
    message("[ERROR] ", item$tag, " (", basename(item$path), "): ", conditionMessage(item$error))
  }
}

sample_tidy <- purrr::map_dfr(parsed_samples, function(item) {
  if (is.null(item$result)) return(tibble())
  dplyr::mutate(item$result, sample_slot = item$tag, .before = 1)
})

# 3. Checking the dates & period labels 
date_check <- sample_tidy |>
  dplyr::distinct(sample_slot, source_file, effective_date, period_label, metric_type, currency) |>
  dplyr::arrange(sample_slot, effective_date, metric_type, period_label)

cat("\n--- DATES & PERIOD LABELS CHECK ---\n")
print(date_check, n = Inf, width = Inf)

# 4. Row counts & NA rates per sample file and metric_type
summary_check <- sample_tidy |>
  dplyr::group_by(sample_slot, source_file, metric_type) |>
  dplyr::summarise(
    n_rows     = dplyr::n(),
    n_sectors  = dplyr::n_distinct(sector),
    n_dates    = dplyr::n_distinct(effective_date),
    n_na       = sum(is.na(amount_inr)),
    pct_na     = round(100 * mean(is.na(amount_inr)), 2),
    min_amount = min(amount_inr, na.rm = TRUE),
    max_amount = max(amount_inr, na.rm = TRUE),
    .groups    = "drop"
  ) |>
  dplyr::arrange(sample_slot, metric_type)

cat("\n--- ROW COUNT & NA RATE SUMMARY (BY METRIC) ---\n")
print(summary_check, n = Inf, width = Inf)

# 5. NA breakdown by period and asset_category
breakdown_check <- sample_tidy |>
  dplyr::group_by(sample_slot, period_label, metric_type, asset_category) |>
  dplyr::summarise(
    n_rows = dplyr::n(),
    n_na   = sum(is.na(amount_inr)),
    pct_na = round(100 * mean(is.na(amount_inr)), 2),
    .groups = "drop"
  ) |>
  dplyr::arrange(sample_slot, metric_type, period_label, asset_category)

cat("\n--- NA BREAKDOWN BY PERIOD & CATEGORY ---\n")
print(breakdown_check, n = Inf, width = Inf)





# All successful parses from `parsed_samples`
all_fpi_28 <- purrr::map_dfr(parsed_samples, ~ .x$result)

# 1. Clean Net Investment table (5 broad categories)
fpi_net_inv <- all_fpi_28 |>
  filter(metric_type == "Net Investment") |>
  select(
    effective_date,
    period_label,
    currency,
    sector,
    asset_category,
    amount_inr,
    source_file
  )

# 2. Clean Total AUC table (standalone Total column per fortnight date)
fpi_auc_total <- all_fpi_28 |>
  filter(metric_type == "AUC") |>
  select(
    effective_date,
    period_label,
    currency,
    sector,
    amount_inr,
    source_file
  )

# Quick sanity checks before SQL
cat("Net Investment rows:", nrow(fpi_net_inv),
    "| Distinct dates:", n_distinct(fpi_net_inv$effective_date), "\n")
cat("AUC Total rows:     ", nrow(fpi_auc_total),
    "| Distinct dates:", n_distinct(fpi_auc_total$effective_date), "\n")

# Check for any accidental duplicate keys
stopifnot(
  nrow(fpi_net_inv) == nrow(distinct(fpi_net_inv, effective_date, period_label, currency, sector, asset_category)),
  nrow(fpi_auc_total) == nrow(distinct(fpi_auc_total, effective_date, period_label, currency, sector))
)

# Check sector names across all 28 files
print(sort(unique(all_fpi_28$sector)))



# 1. Load variables from .renviron into R's environment
stopifnot(file.exists(".renviron"))
readRenviron(".renviron")

# 2. Read your variables inside R
mysql_user <- Sys.getenv("MYSQL_USER")
mysql_pwd  <- Sys.getenv("MYSQL_PWD")
mysql_db   <- Sys.getenv("MYSQL_DB")

stopifnot(nzchar(mysql_user), nzchar(mysql_pwd), nzchar(mysql_db))

# 3. Connecting to MySQL on my computer
con <- dbConnect(
  RMariaDB::MariaDB(),
  user     = mysql_user,
  password = mysql_pwd,
  dbname   = mysql_db,
  host     = "127.0.0.1",
  port     = 3306
)

# 4. Verifying connection
dbGetQuery(con, "SELECT DATABASE() AS db_name, CURRENT_USER() AS active_user;")



dbWriteTable(
  conn      = con,
  name      = "stg_sector_net_inv",
  value     = fpi_net_inv,
  overwrite = TRUE,
  row.names = FALSE
)

dbWriteTable(
  conn      = con,
  name      = "stg_sector_auc_total",
  value     = fpi_auc_total,
  overwrite = TRUE,
  row.names = FALSE
)

# Checking row counts in staging
dbGetQuery(con, "SELECT COUNT(*) AS net_inv_stg_rows FROM stg_sector_net_inv;")
dbGetQuery(con, "SELECT COUNT(*) AS auc_total_stg_rows FROM stg_sector_auc_total;")

dbExecute(con, "
CREATE TABLE IF NOT EXISTS fact_sector_net_inv (
    effective_date  DATE NOT NULL,
    period_label    VARCHAR(40) NOT NULL,
    currency        VARCHAR(10) NOT NULL,
    sector          VARCHAR(150) NOT NULL,
    asset_category  VARCHAR(40) NOT NULL,
    amount_inr      DECIMAL(18, 2) NULL,
    source_file     VARCHAR(255) NULL,
    updated_at      TIMESTAMP DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
    PRIMARY KEY (effective_date, period_label, currency, sector, asset_category)
);
")

dbExecute(con, "
CREATE TABLE IF NOT EXISTS fact_sector_auc_total (
    effective_date  DATE NOT NULL,
    period_label    VARCHAR(40) NOT NULL,
    currency        VARCHAR(10) NOT NULL,
    sector          VARCHAR(150) NOT NULL,
    amount_inr      DECIMAL(18, 2) NULL,
    source_file     VARCHAR(255) NULL,
    updated_at      TIMESTAMP DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
    PRIMARY KEY (effective_date, period_label, currency, sector)
);
")

dbExecute(con, "
INSERT INTO fact_sector_net_inv (
    effective_date, period_label, currency, sector, asset_category, amount_inr, source_file
)
SELECT
    effective_date, period_label, currency, sector, asset_category, amount_inr, source_file
FROM stg_sector_net_inv
ON DUPLICATE KEY UPDATE
    amount_inr  = VALUES(amount_inr),
    source_file = VALUES(source_file);
")

dbExecute(con, "
INSERT INTO fact_sector_auc_total (
    effective_date, period_label, currency, sector, amount_inr, source_file
)
SELECT
    effective_date, period_label, currency, sector, amount_inr, source_file
FROM stg_sector_auc_total
ON DUPLICATE KEY UPDATE
    amount_inr  = VALUES(amount_inr),
    source_file = VALUES(source_file);
")

dbGetQuery(con, "SELECT COUNT(*) AS final_net_inv_rows FROM fact_sector_net_inv;")
dbGetQuery(con, "SELECT COUNT(*) AS final_auc_total_rows FROM fact_sector_auc_total;")
