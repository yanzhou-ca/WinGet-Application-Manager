import pandas as pd
import numpy as np
from pathlib import Path
import json

csv_path = Path(r"C:\Users\Administrator\Documents\Projects-0614\WinGet Application Manager\monitoring\resource-monitor.csv")
df = pd.read_csv(csv_path)

# Convert Timestamp to datetime
df["Timestamp"] = pd.to_datetime(df["Timestamp"])

# Drop first 2 rows as startup warm-up
df = df.iloc[2:].reset_index(drop=True)

metrics = ["WorkingSetMB", "PrivateMemoryMB", "HandleCount", "GdiObjects", "UserObjects", "ThreadCount"]

results = []
for m in metrics:
    series = df[m]
    first_val = series.iloc[0]
    last_val = series.iloc[-1]
    min_val = series.min()
    max_val = series.max()
    delta = last_val - first_val
    
    # Compute linear trend (slope per hour)
    # x in hours since first sample
    x_hours = (df["Timestamp"] - df["Timestamp"].iloc[0]).dt.total_seconds() / 3600.0
    x = x_hours.values
    y = series.values
    
    # Linear regression via least squares
    A = np.vstack([x, np.ones_like(x)]).T
    slope, intercept = np.linalg.lstsq(A, y, rcond=None)[0]
    
    results.append({
        "Metric": m,
        "First": first_val,
        "Last": last_val,
        "Min": min_val,
        "Max": max_val,
        "Delta": delta,
        "SlopePerHour": slope,
    })

results_df = pd.DataFrame(results)
print(results_df.to_string(index=False))
print("\n" + "="*60)
print(f"Total samples after warm-up: {len(df)}")
print(f"Duration after warm-up: {x[-1]:.2f} hours")

# Verdict
suspected = []
row = results_df.set_index("Metric")

if row.loc["WorkingSetMB", "SlopePerHour"] > 50:
    suspected.append("WorkingSetMB")
if row.loc["PrivateMemoryMB", "SlopePerHour"] > 50:
    suspected.append("PrivateMemoryMB")
if row.loc["HandleCount", "SlopePerHour"] > 50:
    suspected.append("HandleCount")
if row.loc["GdiObjects", "SlopePerHour"] > 0:
    suspected.append("GdiObjects")
if row.loc["UserObjects", "SlopePerHour"] > 0:
    suspected.append("UserObjects")

if len(df) < 30:
    verdict = "inconclusive (too few samples)"
elif suspected:
    verdict = f"leak suspected in: {', '.join(suspected)}"
else:
    verdict = "no leak"

print(f"Verdict: {verdict}")
