# DR Investment ROI & Financial Risk Quantification (`roi-analysis.md`)

> **Purpose:** Quantifies PaySecure's multi-region DR investment against expected downtime losses (direct revenue, merchant SLA credits, RBI/NPCI regulatory penalties, merchant churn, and operational recovery cost), supplemented by 1-year and 5-year Value at Risk (VaR) modeling.

---

## 1. Cost of Downtime Baseline (`500 Crore INR/day` GMV | `37.5 Lakh/hr` Revenue)

Every hour of unplanned gateway downtime imposes **five compounding financial losses**:

| Loss Component | Calculation Basis | Per-Hour / Per-Incident Cost | Annual Baseline Exposure (`99.92%` = 7.0 hrs/yr) |
|---|---|---|---|
| **1. Direct Revenue Loss** | `₹500 Cr/day × 1.8% blended MDR / 24 hrs` | **₹37.50 Lakh / hour** (`₹62,500/min`) | `7.0 × ₹37.50L` = **₹262.50 Lakh (₹2.63 Cr)** |
| **2. Merchant SLA Credits** | 2.5% monthly fee rebate triggered on `< 99.95%` SLA breach | ~**₹28.3L / major outage** | **₹85.00 Lakh** |
| **3. Regulatory Fines (RBI/NPCI)** | ₹50L–₹2.00 Cr per P1 outage under PSS Act / NPCI penalties | **₹50L – ₹200L / incident** (plus licence suspension risk) | **₹200.00 Lakh (₹2.00 Cr)** |
| **4. Reputational Merchant Churn** | 0.5%–2.0% attrition of 45,000 merchants post multi-hour outage | ~**₹60L – ₹180L / yr** | **₹180.00 Lakh (₹1.80 Cr)** |
| **5. Operational Recovery Cost** | `500+ engineer-hours @ ₹3,000/hour` per major outage (`3` events/yr) | **₹15.00 Lakh / incident** | **₹45.00 Lakh** |
| **TOTAL EXPECTED LOSS** | **Sum of Direct + Indirect + Regulatory Risk** | — | **₹772.50 Lakh/yr (₹7.73 Cr/yr)** |

---

## 2. Return on Investment (ROI) by DR Tier

| Metric (INR Lakhs / Year) | Baseline (`1.00x`) | Cold Standby (`1.03x`) | Warm Standby (`1.33x`) | **Cost-Optimised Hot (`1.39x` REC)** | Standard Hot (`1.70x`) | Active-Active (`1.92x`) |
|---|---|---|---|---|---|---|
| **Annual DR Spend** | ₹800.00 L | ₹822.00 L | ₹1,060.80 L | **₹1,112.04 L** | ₹1,360.08 L | ₹1,536.00 L |
| **Incremental DR Investment ($\Delta$ Spend)** | ₹0.00 L | ₹22.00 L | ₹260.80 L | **₹312.04 L** | ₹560.08 L | ₹736.00 L |
| **Expected Annual Downtime (Hours)** | `7.00 hrs` | `6.00 hrs` | `1.50 hrs` | **`0.70 hrs` (42 min)** | `0.43 hrs` (26 min) | `0.18 hrs` (11 min) |
| **Expected Annual Downtime + Fine Loss** | ₹772.50 L | ₹695.00 L | ₹336.25 L | **`₹56.25 L`** | ₹41.13 L | ₹19.25 L |
| **Annual Loss Avoided vs. Baseline** | ₹0.00 L | ₹77.50 L | ₹436.25 L | **`₹716.25 L`** | ₹731.38 L | ₹753.25 L |
| **Net Economic Benefit (Avoided - $\Delta$ Spend)** | ₹0.00 L | +₹55.50 L | +₹175.45 L | **+₹404.21 L (+₹4.04 Cr)** | +₹171.30 L | +₹17.25 L |
| **Annual DR Investment ROI (%)** | N/A | 252% *(Non-compliant)* | 67% *(Non-compliant)* | **+129.5% ROI** | +30.6% ROI | +2.3% ROI |

### Key Financial Insights for the Board
1. **Highest Capital Efficiency:** **Cost-Optimised Hot Standby (`1.39x`)** delivers **+129.5% annual ROI** (**₹4.04 Crore/year net economic value** after paying for the entire DR infrastructure!) and reaches payback in **~5.2 months**.
2. **Diminishing Marginal Returns on Active-Active in 2026:** Moving from Cost-Optimised Hot (`1.39x`) to Active-Active (`1.92x`) costs an **extra ₹4.24 Cr/year** solely to save `~0.52 hours` (`₹37L` expected loss avoided), dropping incremental ROI to near break-even (+2.3%)—proving why Active-Active should wait until PaySecure triples volume to `₹1,500 Cr/day` (`2027–2028`).

---

## 3. 1-Year & 5-Year Value at Risk (VaR) Summary

Using a Monte Carlo downtime frequency/severity model (`10,000` simulated years; full methodology in [financial-var-model.md](../09-advanced-sandbox/financial-var-model.md)):
* **Baseline Unmitigated 99% VaR (1-Year Tail Loss):** **₹14.80 Crore** (catastrophic 12-hour regional outage + ₹5 Cr RBI maximum fine + 2% merchant churn).
* **Cost-Optimised Hot Standby (`1.39x`) 99% VaR (1-Year):** **₹1.15 Crore** (**92.2% reduction in tail risk**).
* **5-Year Cumulative Net Present Value (NPV @ 10% discount rate):** Investing `₹3.12 Cr/yr` in Cost-Optimised Hot Standby avoids **`₹27.15 Cr` PV of expected losses** against **`₹11.83 Cr` PV of incremental DR spend** → **`+₹15.32 Crore` 5-Year NPV**.
