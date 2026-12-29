# Foreign Portfolio Investment in India: Flows and Holdings

Are foreign investors leaving India? This project tracks foreign portfolio investor (FPI) net investment and assets under custody (AUC) across 24 sectors and 5 asset classes, using fortnightly NSDL data from August 2024 to November 2026.

## Key findings

**Holdings and flows**
- From 15 August 2024 to November 2026, FPIs were net sellers of ₹1,33,387 crore, yet AUC rose by ₹3,71,416 crore. Valuation and other effects (+₹5,04,803 crore) more than offset the outflow.
- The picture depends on the period. In 2025-26, AUC fell by ₹4,19,392 crore, of which net selling was ₹1,52,692 crore.

**Sectors (equity, August 2024 to November 2026)**
- The largest net selling was in FMCG (₹80,056 crore), Oil, Gas & Consumable Fuels (₹74,333 crore) and Automobiles (₹71,070 crore).
- The largest net buying was in "Others" (₹51,496 crore, a residual category), followed by Telecommunication and Services.
- Counting only each sector's net-selling fortnights, Financial Services ranks first, with 23% of such selling. Its net outflow was smaller (₹61,260 crore).
- In an average fortnight, the three biggest-selling sectors made up about 65% of equity selling.

**Asset classes (2025-26)**
- FPIs were net sellers of equity (₹1,80,836 crore) and net buyers of debt (₹25,810 crore) and mutual funds (₹2,703 crore).
- Q4 (January to March 2026) accounted for about 73% of the year's net equity selling.

## Dashboard

![Flows and holdings](screenshots/page1.png)
![Sector buying and selling](screenshots/page2.png)
![Asset classes and sector groups](screenshots/page3.png)
[Download the Power BI file](powerbi/fpi-flows.pbix) (click "View raw" on the next page)

## Tools and data flow

NSDL web pages → **R** (parsing and cleaning) → **MySQL** (fact and dimension tables, views) → **Power BI** (star schema, DAX, dashboard)

```
fpi-work.R        parses the saved pages and loads the fact tables
sql/Fpi-SQL.sql     dimension tables, views and validation queries
powerbi/            Power BI report
screenshots/        dashboard pages
```

## Notes and limitations

- All amounts are in INR crore.
- 2024-25 (August to March) and 2026-27 (April to November) are part-years.
- "Valuation and other effects" is a residual: change in AUC minus net investment.
- The first fortnight (15 August 2024) has no opening AUC, so it is left out of the valuation comparison. Totals that include it show net investment of -₹1,41,593 crore.
- "Others" is a sector row reported by NSDL.
- The analysis describes what happened. It does not test why.


## Steps followed

1. Saved the NSDL fortnightly sector-wise pages as HTML, one per month.
2. Parsed and cleaned them in R, separating net investment (by asset class) from AUC.
3. Loaded the data into MySQL staging tables, then into fact tables.
4. Created dimension tables for fortnights, sectors and asset classes.
5. Wrote SQL views for fortnight summaries, sector ranking, concentration and AUC change, with queries to check the results.
6. Built a star schema, DAX measures and a three-page dashboard in Power BI.


## Tech stack

- **Languages:** R, SQL, DAX
- **Database:** MySQL
- **Dashboard:** Power BI
- **Key R libraries:** rvest (reading HTML tables), dplyr, tidyr, purrr and stringr (cleaning and reshaping), lubridate (dates), DBI and RMariaDB (database connection)
