# Aurora On-Device Drink Photo Benchmark

This report documents the staged on-device drink photo optimization in Aurora, measured on **Mac synthetic fixtures only** (CPU-only and macOS Vision / on-device `FoundationModels`). **Physical iPhone 17e timings were not measured and remain required before making mobile latency claims.**

> **Honest scaling takeaway (100x is a stretch, not a claim):**
> Only exact content-digest deduplication hits (`duplicate` fixture) achieve `>100x` (`227.58x` CPU-only, `1141.49x` Vision-only, `5458.23x` Vision + FM). First-seen photos hit `4.34x–6.42x` (Vision-only) or `19.32x–27.52x` (Vision + FM) on barcode / fast-OCR early exits, `5.61x–5.68x` (Vision + FM) when Accurate OCR recovers glare/rotated text, and `1.02x–1.11x` on full degraded fallback (`blurred`, `no_match`, `non_drink`) where the Foundation Model timeout (`1.5 s`) bounds worst-case tail latency.

---

## 1. Mac Host Synthetic Benchmarks (Measured)

### Environment & Methodology
- **Host**: Apple M1 Max (10-core CPU), macOS 27.0.1 (`26A434`), Swift `6.4` (`AuroraCore` release build via `swift build --disable-sandbox -j 2 -c release --product DrinkPhotoBenchmark`).
- **No personal media, no cloud calls, no iOS Simulator (reserved), no native `xcodebuild` build/install.**
- **Synthetic fixtures** (`2400×3200` JPEG; `3200×2400` for 90°-rotated `rotation`): generated programmatically in [`SyntheticFixtures.swift`](AuroraCore/Sources/DrinkPhotoBenchmark/SyntheticFixtures.swift).
  1. `coke`: Red Coca-Cola 12 fl oz can + crisp EAN-13 barcode `0049000008739` (`fdc:2519531`).
  2. `coke_ocr`: Front-of-can red Coca-Cola 12 fl oz (`"Coca-Cola"`, `"ORIGINAL TASTE"`, `"12 FL OZ (355 mL)"`), no barcode.
  3. `zero_sugar`: Black/red `"Coca-Cola"`, `"ZERO SUGAR"`, `"7.5 FL OZ (225 mL)"` (`fdc:2705323`), no barcode.
  4. `blurred`: Heavily downsampled/upsampled `"Red Bull"`, `"ENERGY DRINK"`, `"8.4 FL OZ (250 mL)"` can.
  5. `glare`: `"CELSIUS"`, `"SPARKLING"`, `"12 FL OZ (355 mL)"` can with diagonal white specular glare band.
  6. `rotation`: `"CELSIUS"`, `"ENERGY DRINK"`, `"12 FL OZ (355 mL)"` rotated 90° clockwise in pixel buffer.
  7. `no_match`: Unknown `"SOLARIS BOTANICAL"`, `"SPARKLING TONIC"`, `"12 FL OZ (355 mL)"` can.
  8. `non_drink`: `"QUARTERLY BUDGET REPORT"` spreadsheet page (non-drink).
  9. `duplicate`: Exact repeat JPEG bytes of `coke` submitted against a warm `DrinkPhotoDedupCache`.

### 1A. Mac Verification Outcomes (`DrinkPhotoBenchmark --verify`, Vision-Only)

All 9 synthetic fixtures passed safety and accuracy checks (`DrinkPhotoConfirmation.autosaveEnabled == false`, no unverified mg scaling, ambiguous ties stay unconfident/editable):

| Fixture | Early Exit | Dedup Hit | Match Outcome | Safety / Editability |
| --- | --- | --- | --- | --- |
| `coke` | `exactBarcode` | `false` | `candidates(1, confident=true, top=fdc:2519531)` (`1.00`) | Barcode preselected, editable before Save |
| `coke_ocr` | `highConfidenceOCR` | `false` | `candidates(5, confident=false, top=fdc:2519531)` (`1.00`) | Ambiguous 12 oz SKUs stay `entry == nil` until user picks |
| `zero_sugar` | `highConfidenceOCR` | `false` | `candidates(5, confident=false, top=fdc:2705323)` (`1.00`) | Zero Sugar ranked #1 over regular Coke |
| `blurred` | `none` | `false` | `candidates(2, confident=false, top=fdc:173210)` (`0.41`) | Fast OCR skipped early exit; fell back to Accurate OCR + Classify |
| `glare` | `highConfidenceOCR` | `false` | `candidates(1, confident=true, top=mfr:celsius)` (`0.93`) | Escalated from Fast OCR to Accurate OCR; skipped Classify/FM |
| `rotation` | `highConfidenceOCR` | `false` | `candidates(3, confident=false, top=mfr:celsius)` (`1.00`) | Escalated from Fast OCR to Accurate OCR; skipped Classify/FM |
| `no_match` | `none` | `false` | `noMatch` | Opens Not in Database; `draft == nil` |
| `non_drink` | `none` | `false` | `noMatch` | Opens Not in Database; `draft == nil` |
| `duplicate` | `dedupCache` | `true` | `candidates(1, confident=true, top=fdc:2519531)` (`1.00`) | Reuses cached observation with 0 Vision/FM work |

### 1B. Mac CPU-Only Benchmark (Sandboxed, `--cpu-only --iterations 9 --warmup 1`)

Measures pure CPU stages only inside the sandbox (`ImageIO` decode+downscale `2048px` vs `1280px`, SHA-256 digest dedup, and `DrinkPhotoMatcher` lookup/scoring). Vision and FoundationModels are skipped in this mode.

| Fixture | Base Norm 2048 p50 / p95 (ms) | Opt Norm 1280 p50 / p95 (ms) | Opt Dedup+Match p50 / p95 (ms) | CPU Total Base p50 (ms) | CPU Total Opt p50 (ms) | Speedup |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `coke` | 45.53 / 46.06 | 15.99 / 16.56 | 0.21 / 0.24 | 45.54 | 16.20 | 2.81x |
| `coke_ocr` | 47.39 / 83.07 | 15.99 / 19.10 | 4.37 / 15.67 | 51.59 | 20.36 | 2.53x |
| `zero_sugar` | 46.47 / 48.69 | 16.28 / 16.78 | 2.32 / 2.58 | 48.59 | 18.60 | 2.61x |
| `blurred` | 46.73 / 48.97 | 16.72 / 22.98 | 2.83 / 2.99 | 49.30 | 19.54 | 2.52x |
| `glare` | 45.74 / 46.39 | 15.75 / 16.28 | 2.34 / 2.66 | 47.88 | 18.10 | 2.65x |
| `rotation` | 46.12 / 56.08 | 15.68 / 21.84 | 2.50 / 4.88 | 48.48 | 18.17 | 2.67x |
| `no_match` | 47.80 / 49.81 | 16.00 / 19.13 | 2.97 / 3.21 | 50.59 | 18.97 | 2.67x |
| `non_drink` | 48.74 / 50.42 | 16.36 / 17.73 | 2.67 / 3.80 | 51.16 | 19.03 | 2.69x |
| `duplicate` | 48.45 / 60.47 | 0.00 / 0.00 | 0.21 / 0.27 | 48.46 | 0.21 | 227.58x |

### 1C. Mac Vision-Only Benchmark (`--verify --iterations 7 --warmup 1`, `fm=false`)

Measures real macOS Apple Vision (`VNDetectBarcodesRequest`, `VNRecognizeTextRequest` `.fast` / `.accurate`, `VNClassifyImageRequest`) on the M1 Max host (`BypassSandbox: true` required for `IOSurface` / `CVPixelBufferPool`). Baseline runs `2048px` normalization + Barcode + Accurate OCR + Classification unconditionally; Optimized runs `1280px` normalization + staged early exits. (Where `FM Opt` shows `~3.5–3.9 ms` on full-fallback fixtures when `fm=false`, that is the `768px` pre-downscale prior to the no-op FM closure.)

| Fixture | Path | Norm Base / Opt p50 (p95) | Barcode Base / Opt p50 (p95) | OCR Base / Opt p50 (p95) | Classify Base / Opt p50 (p95) | FM Base / Opt p50 (p95) | Match Base / Opt p50 (p95) | Total Base p50 / p95 (ms) | Total Opt p50 / p95 (ms) | Speedup |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | ---: |
| `coke` | `exactBarcode` | 54.39 (56.97) / 23.90 (38.36) | 15.81 (20.25) / 13.65 (16.51) | 153.03 (171.81) / 0.00 (0.00) | 13.42 (16.56) / 0.00 (0.00) | 0.00 (0.00) / 0.00 (0.00) | 0.01 (0.01) / 0.01 (0.02) | 239.33 / 262.30 | 37.30 / 52.71 | 6.42x |
| `coke_ocr` | `highConfidenceOCR` | 53.42 (55.84) / 22.48 (27.32) | 16.78 (20.07) / 13.53 (16.21) | 155.21 (166.82) / 12.05 (17.09) | 14.15 (17.12) / 0.00 (0.00) | 0.00 (0.00) / 0.00 (0.00) | 4.54 (4.68) / 4.29 (4.63) | 242.10 / 263.94 | 55.77 / 59.92 | 4.34x |
| `zero_sugar` | `highConfidenceOCR` | 53.36 (57.39) / 22.28 (23.70) | 16.57 (17.84) / 14.07 (16.91) | 153.74 (170.50) / 12.41 (13.46) | 13.81 (17.06) / 0.00 (0.00) | 0.00 (0.00) / 0.00 (0.00) | 2.42 (2.52) / 2.12 (2.19) | 243.11 / 260.34 | 51.26 / 54.52 | 4.74x |
| `blurred` | `none` | 57.01 (59.21) / 23.48 (25.48) | 17.68 (18.87) / 16.50 (17.67) | 137.25 (159.83) / 157.24 (176.99) | 16.95 (18.03) / 15.95 (16.43) | 0.00 (0.00) / 3.88 (4.19) | 1.70 (3.64) / 3.73 (3.86) | 227.43 / 253.45 | 223.58 / 239.74 | 1.02x |
| `glare` | `highConfidenceOCR` | 56.37 (58.32) / 23.01 (27.55) | 17.47 (18.06) / 16.34 (17.28) | 161.87 (180.01) / 158.18 (192.66) | 17.05 (17.90) / 0.00 (0.00) | 0.00 (0.00) / 0.00 (0.00) | 2.63 (2.79) / 4.83 (5.02) | 251.79 / 272.30 | 205.84 / 238.07 | 1.22x |
| `rotation` | `highConfidenceOCR` | 54.50 (56.12) / 22.31 (23.91) | 15.32 (17.41) / 13.59 (16.72) | 162.03 (168.73) / 159.60 (199.61) | 13.80 (17.03) / 0.00 (0.00) | 0.00 (0.00) / 0.00 (0.00) | 2.72 (2.95) / 2.92 (3.29) | 249.44 / 257.36 | 200.95 / 241.83 | 1.24x |
| `no_match` | `none` | 54.96 (59.78) / 22.27 (25.05) | 15.37 (17.93) / 15.59 (17.24) | 160.35 (179.14) / 162.96 (204.81) | 13.97 (22.75) / 13.89 (19.09) | 0.00 (0.00) / 3.56 (4.95) | 3.29 (5.40) / 9.61 (17.34) | 251.61 / 278.59 | 229.16 / 275.34 | 1.10x |
| `non_drink` | `none` | 54.16 (59.26) / 22.27 (25.32) | 14.79 (16.53) / 12.69 (13.79) | 139.59 (165.59) / 154.43 (184.59) | 11.98 (13.89) / 11.13 (12.76) | 0.00 (0.00) / 3.46 (3.61) | 3.61 (3.78) / 10.84 (11.37) | 229.75 / 253.33 | 215.70 / 250.93 | 1.07x |
| `duplicate` | `dedupCache` | 55.22 (57.68) / 0.00 (0.00) | 17.35 (19.69) / 0.00 (0.00) | 171.56 (199.06) / 0.00 (0.00) | 16.26 (17.32) / 0.00 (0.00) | 0.00 (0.00) / 0.00 (0.00) | 0.01 (0.01) / 0.00 (0.00) | 260.50 / 291.33 | 0.23 / 0.25 | 1141.49x |

### 1D. Mac Vision + On-Device `FoundationModels` Benchmark (`--fm --iterations 3 --warmup 1`, `fm=true`)

Measures live Apple on-device `SystemLanguageModel.default` with `Attachment(cgImage)` (`768px` max side on optimized fallback, `2048px` on baseline) alongside Vision on the M1 Max host.

| Fixture | Path | Norm Base / Opt p50 (p95) | Barcode Base / Opt p50 (p95) | OCR Base / Opt p50 (p95) | Classify Base / Opt p50 (p95) | FM Base / Opt p50 (p95) | Match Base / Opt p50 (p95) | Total Base p50 / p95 (ms) | Total Opt p50 / p95 (ms) | Speedup |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | ---: |
| `coke` | `exactBarcode` | 52.72 (52.75) / 25.62 (26.04) | 14.35 (14.36) / 12.61 (13.65) | 190.21 (190.44) / 0.00 (0.00) | 20.55 (21.83) / 0.00 (0.00) | 793.53 (885.04) / 0.00 (0.00) | 0.01 (0.01) / 0.01 (0.01) | 1069.68 / 1164.27 | 38.86 / 39.48 | 27.52x |
| `coke_ocr` | `highConfidenceOCR` | 52.60 (53.30) / 21.38 (25.58) | 13.97 (14.74) / 12.45 (12.78) | 174.89 (185.14) / 15.58 (16.23) | 20.76 (21.22) / 0.00 (0.00) | 797.25 (850.86) / 0.00 (0.00) | 3.95 (3.97) / 4.18 (4.24) | 1053.18 / 1127.26 | 54.50 / 58.16 | 19.32x |
| `zero_sugar` | `highConfidenceOCR` | 53.21 (56.65) / 20.94 (21.08) | 14.22 (15.28) / 11.72 (12.08) | 177.45 (186.22) / 13.39 (15.04) | 19.74 (20.91) / 0.00 (0.00) | 793.80 (869.42) / 0.00 (0.00) | 2.07 (2.28) / 2.10 (2.12) | 1059.53 / 1145.92 | 48.70 / 49.66 | 21.76x |
| `blurred` | `none` | 53.71 (77.35) / 22.05 (24.52) | 17.15 (23.06) / 12.49 (12.91) | 168.40 (202.14) / 171.98 (187.20) | 17.20 (21.09) / 18.86 (19.93) | 915.52 (922.55) / 851.31 (857.48) | 1.86 (2.00) / 3.90 (4.05) | 1167.09 / 1248.05 | 1086.10 / 1097.53 | 1.07x |
| `glare` | `highConfidenceOCR` | 57.00 (57.23) / 21.48 (21.67) | 19.62 (19.63) / 12.28 (13.05) | 163.16 (165.52) / 189.63 (192.91) | 20.02 (20.34) / 0.00 (0.00) | 1020.79 (1041.35) / 0.00 (0.00) | 2.54 (2.77) / 4.77 (4.90) | 1279.78 / 1306.28 | 228.25 / 231.80 | 5.61x |
| `rotation` | `highConfidenceOCR` | 57.35 (61.48) / 21.36 (22.23) | 19.24 (19.83) / 12.20 (13.10) | 175.25 (198.81) / 175.67 (177.27) | 19.45 (19.87) / 0.00 (0.00) | 924.38 (929.19) / 0.00 (0.00) | 2.40 (2.55) / 3.07 (3.10) | 1203.32 / 1225.31 | 212.01 / 214.96 | 5.68x |
| `no_match` | `none` | 55.38 (73.08) / 21.56 (22.50) | 17.06 (21.29) / 13.69 (13.96) | 197.31 (233.54) / 189.13 (200.86) | 20.78 (20.88) / 18.45 (18.84) | 1189.69 (1219.13) / 1143.41 (1168.13) | 3.78 (4.13) / 10.17 (10.44) | 1482.81 / 1571.70 | 1395.92 / 1434.03 | 1.06x |
| `non_drink` | `none` | 76.65 (77.49) / 21.40 (21.50) | 22.01 (22.64) / 12.39 (12.46) | 203.84 (206.27) / 176.32 (199.30) | 20.59 (22.79) / 16.15 (19.73) | 875.89 (902.44) / 849.82 (861.09) | 3.96 (4.10) / 11.33 (11.66) | 1206.01 / 1232.50 | 1086.23 / 1125.96 | 1.11x |
| `duplicate` | `dedupCache` | 56.13 (56.89) / 0.00 (0.00) | 17.32 (18.89) / 0.00 (0.00) | 178.68 (191.73) / 0.00 (0.00) | 19.84 (20.24) / 0.00 (0.00) | 800.55 (879.57) / 0.00 (0.00) | 0.01 (0.01) / 0.00 (0.00) | 1072.54 / 1166.30 | 0.20 / 0.20 | 5458.23x |

---

## 2. Physical iPhone 17e Timings — Not Measured (Still Needed)

- **Physical iPhone 17e timings**: **Not measured.** Neither a physical iPhone 17e nor any other iOS hardware was tested in this session.
- **iOS Simulator**: Reserved and **not used**.
- **Native Xcode build (`xcodebuild`)**: Not executed in this session per task constraints (`Aurora/Services/DrinkPhotoAnalyzer.swift` and `Aurora/Screens/PhotoLog/DrinkPhotoSheet.swift` were updated to call `DrinkPhotoPipeline` and `DrinkPhotoVisionBackend`, and `CopyRulesSourceScanTests` verified string literals across `Aurora/` and `AuroraCore/Sources/`).
- **Remaining device work**: Run on physical iPhone 17e (both Vision-only and iOS 27 on-device Foundation Model paths) with real camera captures, HEIC decoding, curved/reflective cans, and thermal/ANE measurements.

---

## 3. Limitations & Accuracy Safeguards

1. **Synthetic 2D renders vs. real camera photos**: Synthetic cans lack cylindrical distortion, complex specular reflections, depth-of-field defocus, and busy café backgrounds; Vision `VNClassifyImageRequest` also did not emit a high-confidence non-drink label (`>= 0.35`) on the synthetic white `non_drink` rectangle, so `non_drink` fell through to FM (`1.07x`) in live Vision+FM runs (whereas mock classification tests verify `.nonDrinkClassification` skips FM when `topNonDrinkConfidence >= 0.35` with no drink/container cue).
2. **Mac M1 Max ≠ iPhone 17e**: M1 Max desktop memory bandwidth, Neural Engine, thermal headroom, and macOS Vision runtime differ from A-series iPhone 17e execution and real camera `UIImage`/HEIC inputs.
3. **100x claim boundary**: Only cache-hit duplicates exceed `100x`. Early exits yield `4.3x–6.4x` (Vision-only) and `19.3x–27.5x` (Vision+FM), while unreadable/degraded fallback cases remain `~1.0x–1.1x` bounded by the `1.5 s` FM timeout.
4. **Safety & editability preserved**:
   - `DrinkPhotoConfirmation.autosaveEnabled` remains `false`.
   - Ambiguous matches (e.g., `coke_ocr` tying across multiple 12 fl oz Coca-Cola SKUs, or `zero_sugar` at an unbundled 12 fl oz size) keep `confident == false` and require explicit user selection or manual entry—never inventing or scaling published mg.
   - `DrinkPhotoDedupCache` is strictly in-memory, bounded (`capacity = 16`, `TTL = 300 s`), stores only SHA-256 digests and observations (never pixels/files), and excludes timed-out or cancelled runs.
