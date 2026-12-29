-- Run once on a new database, after the R script has created the fact tables.
-- Creates the dimension tables and views used in Power BI.
-- Also contains the check queries used to validate the data.

CREATE TABLE dim_fortnight (
  fortnight_end      DATE        PRIMARY KEY,
  fortnight_start    DATE        NOT NULL,
  month_start        DATE        NOT NULL,
  calendar_year      SMALLINT    NOT NULL,
  calendar_quarter   TINYINT     NOT NULL,
  fiscal_year        VARCHAR(7)  NOT NULL,
  fiscal_quarter     TINYINT     NOT NULL,
  fortnight_in_month TINYINT     NOT NULL
);

INSERT INTO dim_fortnight
SELECT DISTINCT
  effective_date,
  CASE WHEN DAY(effective_date) = 15
       THEN CAST(DATE_FORMAT(effective_date, '%Y-%m-01') AS DATE)
       ELSE DATE_ADD(CAST(DATE_FORMAT(effective_date, '%Y-%m-01') AS DATE), INTERVAL 15 DAY)
  END,
  CAST(DATE_FORMAT(effective_date, '%Y-%m-01') AS DATE),
  YEAR(effective_date),
  QUARTER(effective_date),
  CONCAT(YEAR(effective_date) - (MONTH(effective_date) < 4), '-',
         RIGHT(YEAR(effective_date) + (MONTH(effective_date) >= 4), 2)),
  ((MONTH(effective_date) + 8) % 12) DIV 3 + 1,
  CASE WHEN DAY(effective_date) = 15 THEN 1 ELSE 2 END
FROM fact_sector_net_inv;

SELECT * FROM dim_fortnight ORDER BY fortnight_end LIMIT 5;
SELECT COUNT(*) AS fortnights FROM dim_fortnight;

SELECT fortnight_start, prev_end
FROM (
  SELECT fortnight_start,
         LAG(fortnight_end) OVER (ORDER BY fortnight_end) AS prev_end
  FROM dim_fortnight
) t
WHERE prev_end IS NOT NULL
  AND DATEDIFF(fortnight_start, prev_end) <> 1;
  
SELECT d.fortnight_end,
       SUM(f.amount_inr) AS total_net_inr_cr
FROM fact_sector_net_inv f
JOIN dim_fortnight d ON d.fortnight_end = f.effective_date
WHERE f.currency = 'INR'
GROUP BY d.fortnight_end
ORDER BY d.fortnight_end DESC
LIMIT 6;

SELECT DISTINCT asset_category FROM fact_sector_net_inv ORDER BY asset_category;
SELECT count(distinct(sector)) FROM fact_sector_net_inv ORDER BY sector;

CREATE OR REPLACE VIEW v_fortnight_summary AS
WITH by_fortnight AS (
  -- one row per fortnight: total and equity net investment, summed over all sectors
  SELECT effective_date,
         SUM(amount_inr) AS total_net_inr_cr,
         SUM(CASE WHEN LOWER(asset_category) = 'equity' THEN amount_inr ELSE 0 END) AS equity_net_inr_cr
  FROM fact_sector_net_inv
  WHERE currency = 'INR'
  GROUP BY effective_date
),
equity_by_sector AS (
  -- one row per fortnight and sector: net equity investment
  SELECT effective_date, sector, SUM(amount_inr) AS equity_net
  FROM fact_sector_net_inv
  WHERE currency = 'INR' AND LOWER(asset_category) = 'equity'
  GROUP BY effective_date, sector
),
breadth AS (
  -- how many sectors were net sold, net bought, or flat in each fortnight
  SELECT effective_date,
         SUM(equity_net < 0) AS sectors_selling,
         SUM(equity_net > 0) AS sectors_buying,
         SUM(equity_net = 0) AS sectors_flat
  FROM equity_by_sector
  GROUP BY effective_date
)
SELECT d.fortnight_end, d.fortnight_start, d.fiscal_year, d.fiscal_quarter,
       f.total_net_inr_cr, f.equity_net_inr_cr,
       b.sectors_selling, b.sectors_buying, b.sectors_flat
FROM dim_fortnight d
JOIN by_fortnight f ON f.effective_date = d.fortnight_end
JOIN breadth b      ON b.effective_date = d.fortnight_end;

SELECT * FROM v_fortnight_summary ORDER BY fortnight_end DESC LIMIT 8;
SELECT COUNT(*) AS fortnights FROM v_fortnight_summary;
SELECT * FROM v_fortnight_summary WHERE sectors_selling + sectors_buying + sectors_flat <> 24;

SELECT fortnight_end, total_net_inr_cr, equity_net_inr_cr, sectors_selling, sectors_buying, sectors_flat
FROM v_fortnight_summary
WHERE fortnight_end BETWEEN '2026-01-15' AND '2026-07-15'
ORDER BY fortnight_end;

CREATE OR REPLACE VIEW v_sector_equity AS
WITH eq AS (
  SELECT effective_date, sector, SUM(amount_inr) AS equity_net
  FROM fact_sector_net_inv
  WHERE currency = 'INR' AND LOWER(asset_category) = 'equity'
  GROUP BY effective_date, sector
)
SELECT d.fortnight_end,
       d.fiscal_year,
       eq.sector,
       eq.equity_net,
       RANK() OVER (PARTITION BY eq.effective_date ORDER BY eq.equity_net ASC) AS selling_rank,
       GREATEST(-eq.equity_net, 0) AS selling_inr_cr,
       GREATEST(-eq.equity_net, 0)
         / NULLIF(SUM(GREATEST(-eq.equity_net, 0)) OVER (PARTITION BY eq.effective_date), 0)
         AS share_of_selling
FROM eq
JOIN dim_fortnight d ON d.fortnight_end = eq.effective_date;

SELECT sector, equity_net, selling_rank, ROUND(share_of_selling * 100, 1) AS pct_of_selling
FROM v_sector_equity
WHERE fortnight_end = '2026-03-31'
ORDER BY selling_rank
LIMIT 5;

SELECT fortnight_end, ROUND(SUM(share_of_selling), 4) AS total_share
FROM v_sector_equity
GROUP BY fortnight_end
HAVING ABS(SUM(share_of_selling) - 1) > 0.0001;

CREATE OR REPLACE VIEW v_concentration AS
SELECT fortnight_end,
       fiscal_year,
       SUM(selling_inr_cr)                                    AS total_selling_inr_cr,
       SUM(CASE WHEN selling_rank = 1 THEN share_of_selling END)  AS top1_share,
       SUM(CASE WHEN selling_rank <= 3 THEN share_of_selling END) AS top3_share,
       SUM(share_of_selling * share_of_selling)               AS hhi
FROM v_sector_equity
WHERE selling_inr_cr > 0
GROUP BY fortnight_end, fiscal_year
HAVING SUM(selling_inr_cr) > 0;

SELECT COUNT(*) AS fortnights_with_selling FROM v_concentration;
SELECT fortnight_end, ROUND(top1_share, 3) AS top1, ROUND(top3_share, 3) AS top3, ROUND(hhi, 3) AS hhi
FROM v_concentration
WHERE fortnight_end IN ('2026-03-15', '2026-03-31', '2026-06-15')
ORDER BY fortnight_end;
SELECT * FROM v_concentration WHERE top3_share < top1_share OR top3_share > 1.0001;

SELECT * FROM v_concentration
WHERE hhi < top1_share * top1_share - 0.0001 OR hhi > top1_share + 0.0001;

SELECT count(DISTINCT( sector)) FROM fact_sector_net_inv ORDER BY sector;
SELECT DISTINCT asset_category FROM fact_sector_net_inv ORDER BY asset_category;

CREATE TABLE dim_sector (
  sector_id    INT AUTO_INCREMENT PRIMARY KEY,
  sector_name  VARCHAR(80) NOT NULL UNIQUE,
  sector_group VARCHAR(40) NULL
);
INSERT INTO dim_sector (sector_name)
SELECT DISTINCT sector FROM fact_sector_net_inv ORDER BY sector;

CREATE TABLE dim_asset_category (
  category_id    INT AUTO_INCREMENT PRIMARY KEY,
  category_name  VARCHAR(40) NOT NULL UNIQUE,
  sort_order     TINYINT NULL
);
INSERT INTO dim_asset_category (category_name)
SELECT DISTINCT asset_category FROM fact_sector_net_inv ORDER BY asset_category;

CREATE OR REPLACE VIEW vw_auc_fortnightly_delta AS
WITH auc_series AS (
  SELECT
    a.sector,
    a.effective_date AS fortnight_end,
    a.amount_inr AS auc_inr,
    LAG(a.amount_inr) OVER (
      PARTITION BY a.sector
      ORDER BY a.effective_date
    ) AS prev_auc_inr,
    LAG(a.effective_date) OVER (
      PARTITION BY a.sector
      ORDER BY a.effective_date
    ) AS prev_fortnight_end
  FROM fact_sector_auc_total a
  JOIN dim_fortnight d
    ON d.fortnight_end = a.effective_date
),
net_flows AS (
  SELECT
    sector,
    effective_date AS fortnight_end,
    SUM(amount_inr) AS net_inv_inr
  FROM fact_sector_net_inv
  GROUP BY sector, effective_date
)
SELECT
  s.sector,
  s.fortnight_end,
  s.prev_fortnight_end,
  s.auc_inr,
  s.prev_auc_inr,
  (s.auc_inr - s.prev_auc_inr) AS auc_change_inr,
  ROUND((s.auc_inr - s.prev_auc_inr) / NULLIF(s.prev_auc_inr, 0) * 100, 2) AS auc_pct_change,
  n.net_inv_inr AS net_inv_inr,
  (s.auc_inr - s.prev_auc_inr) - n.net_inv_inr AS implied_valuation_change_inr
FROM auc_series s
LEFT JOIN net_flows n
  ON n.sector = s.sector
 AND n.fortnight_end = s.fortnight_end;
 
 UPDATE dim_sector SET sector_group = CASE
  WHEN sector_name LIKE '%Financial%' THEN 'Financials'
  WHEN sector_name LIKE '%Fast Moving%' OR sector_name LIKE '%Consumer Durables%'
    OR sector_name LIKE '%Consumer Services%' OR sector_name LIKE '%Textile%'
    OR sector_name LIKE '%Media%' THEN 'Consumer & media'
  WHEN sector_name LIKE '%Automobile%' OR sector_name LIKE '%Capital Goods%'
    OR TRIM(sector_name) = 'Construction' THEN 'Industrials & autos'
  WHEN sector_name LIKE '%Chemical%' OR sector_name LIKE '%Metal%'
    OR sector_name LIKE '%Forest%' OR sector_name LIKE '%Construction Materials%' THEN 'Materials'
  WHEN sector_name LIKE '%Oil%' OR TRIM(sector_name) = 'Power'
    OR TRIM(sector_name) = 'Utilities' THEN 'Energy & utilities'
  WHEN sector_name LIKE '%Information Technology%' OR sector_name LIKE '%Telecom%' THEN 'Technology & telecom'
  WHEN sector_name LIKE '%Health%' THEN 'Healthcare'
  WHEN sector_name LIKE '%Realty%' THEN 'Real estate'
  ELSE 'Services & others'
END
WHERE sector_id > 0;

UPDATE dim_asset_category SET sort_order = CASE
  WHEN category_name LIKE 'Equity%' THEN 1
  WHEN category_name LIKE 'Debt%' THEN 2
  WHEN category_name LIKE 'Hybrid%' THEN 3
  WHEN category_name LIKE 'Mutual%' THEN 4
  ELSE 5
END
WHERE category_id > 0;

SELECT sector_group, COUNT(*) AS sectors FROM dim_sector GROUP BY sector_group ORDER BY sector_group;
SELECT * FROM dim_asset_category ORDER BY sort_order;

SELECT DISTINCT f.sector FROM fact_sector_net_inv f
LEFT JOIN dim_sector s ON s.sector_name = f.sector WHERE s.sector_id IS NULL;

SELECT DISTINCT f.asset_category FROM fact_sector_net_inv f
LEFT JOIN dim_asset_category c ON c.category_name = f.asset_category WHERE c.category_id IS NULL;

SELECT COUNT(*) AS missing_flows
FROM vw_auc_fortnightly_delta
WHERE net_inv_inr IS NULL;

SELECT a.fortnight_end, a.net_sum, s.total_net_inr_cr
FROM (SELECT fortnight_end, SUM(net_inv_inr) AS net_sum
      FROM vw_auc_fortnightly_delta GROUP BY fortnight_end) a
JOIN v_fortnight_summary s ON s.fortnight_end = a.fortnight_end
WHERE ABS(a.net_sum - s.total_net_inr_cr) > 0.5;

SELECT effective_date, SUM(amount_inr) AS auc_total_inr_cr
FROM fact_sector_auc_total
GROUP BY effective_date
ORDER BY effective_date DESC
LIMIT 2;

UPDATE dim_sector SET sector_group = 'Government securities'
WHERE sector_name LIKE '%Sovereign%' AND sector_id > 0;

UPDATE dim_sector SET sector_group = 'Other / unclassified'
WHERE TRIM(sector_name) = 'Others' AND sector_id > 0;

UPDATE dim_sector SET sector_group = 'Services & diversified'
WHERE sector_group = 'Services & others' AND sector_id > 0;

SELECT DISTINCT currency FROM fact_sector_net_inv;
