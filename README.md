# Skyddsvärda Träd (Fältrapportör för skyddsvärda träd)

**Field tool for mapping and documenting veteran and ancient trees (*särskilt skyddsvärda träd*) — available as a native iOS app (`Skyddsvärda Träd`, `v0.1.0 build 6`) and a mobile-first web app (PWA), prepared for manual import into SLU Artportalen (`Projekt: Skyddsvärda träd`).**

**Web app (PWA):** `https://jakubpelka.github.io/skyddstrad-field-reporter/`  
**Native iOS app:** `ios/` (`Skyddsvärda Träd`, iOS 18+, SwiftUI + MapKit + Siri + hands-free voice dialogue).  
**Distribution / pricing model:** Not yet decided (private field testing and product evaluation phase).  
**Affiliation disclaimer:** Created by **Perun Utveckling & Handel AB** (`perun.se`). This is **not** an official SLU, Artdatabanken, Artportalen, or Länsstyrelsen application and does not publish directly to Artportalen.

---

## Why Document Veteran Trees? — Conservation Impact & Field Scenarios

Ancient, giant, and hollow trees are biodiversity hotspots. A single veteran oak, ash, or lime can host hundreds of species — providing nesting and roosting cavities for **birds** and **bats**, wood-mould (*mulm*) microhabitats for red-listed **beetles and insects**, and bark substrates for rare **lichens, mosses, and fungi**.

Yet many valuable trees across landscapes, pastures, parks, and forests remain unmapped or lack updated vitality/management records. Making regional tree inventory fast and effortless directly helps conservationists, arborists, landowners, and citizen scientists keep records current so valuable trees are recognized and protected in forestry and land-use planning.

### Real-World Field Scenarios
- **Tape measure in both hands (`Röstguide` hands-free voice dialogue):** Wrap a tape measure around a 4-meter oak trunk and talk through only the mandatory fields — no tapping required. Say **`"Hej Siri, rapportera skyddsvärda träd"`**, answer each prompt, say **`"Hoppa över"`** to skip a field, **`"Nästa träd"`** to save and immediately lock GPS for the next tree, or add a note at **`"Vill du lägga till kommentar?"`**.
- **Cold weather, gloves, rain, or brushy terrain:** Dictate species, circumference, status, vitality, cavity size, and management need via iPhone or Bluetooth headset/AirPods without removing gloves.
- **Checking existing trees before measuring:** Load both public SLU tree layers (**Artportalen** and **f.d. Trädportalen**) directly on the map, inspect previous circumference/status/date records, micro-snap within 5 meters to an existing tree point, and receive automatic duplicate alerts within 20 meters.
- **Marking a tree remotely on the map:** Tap any point on the map — even kilometers from your current GPS location — and the app automatically calculates distances and selects the nearest `Lokalnamn` relative to that tapped tree point.

---

## Features & Functions

### Native iOS App (`ios/`, `v0.1.0 build 6`)
- **On-Device LiDAR Trunk Measurement Prototype (Issue #8 — LiDAR-equipped iPhones/iPads):**
  - Launch directly from the `Stamomkrets` field (`LiDAR` button); non-LiDAR devices or denied camera permission fall back cleanly to manual tape input.
  - Uses native ARKit scene depth + confidence + camera poses (`RSTLiDARCore`, 100% local on-device, zero cloud upload) with live world-registered point-cloud coverage overlay and a **mandatory live virtual cylinder & measurement ring** from the first valid provisional fit.
  - Supports both **`Smalast ≤ 1,3 m`** (Naturvårdsverket veteran-tree protocol) and **`DBH 1,3 m`**, slices perpendicular to leaning stem axes, rejects shrubs/neighbouring stems, qualifies irregular cross-sections, and flags estimates near SST thresholds (`126 cm` / `314 cm`) for tape verification.
  - **`Slutför`** immediately fills the editable `Stamomkrets` field without altering GPS/locality; **`Avbryt`** discards without overwriting.
  - On-demand **2D transverse cross-section viewer** (solid measured arc vs dashed mathematically inferred arc + metric scale + pan/zoom), **interactive 3D point-cloud + cylinder + slice viewer**, and explicit uncompressed **LAS 1.2** export (actual measured points only, local metric frame, session-scoped temp cache swept on relaunch).
- **Interactive Apple Maps (`MapKit`) + Public SLU Tree Layers:**
  - Standard & hybrid satellite map view.
  - Queries SLU's public ArcGIS FeatureServer (`itemId: 3e9aa2c4fe1243d0afb181b8db1de1a4`) for both **Layer 0 (`Artportalen`)** and **Layer 1 (`f.d. Trädportalen`)**, with offline fallback to sample data.
  - Separates continuous user GPS tracking (`GPS på` / `Stoppa GPS`) from the **locked tree point** (`Lås GPS som träd` or map tap).
  - Tap any existing tree pin to inspect recorded species, date, project, locality, circumference, status, hollow stage, management need, and ID — or reuse its exact point and `Lokalnamn`.
  - Configurable **micro-snapping (≤ 5 m)** to existing trees and **duplicate warning (≤ 20 m)** against both SLU records and local drafts.
- **Hands-Free Voice Dialogue (`Röstguide`) & Siri:**
  - Native Swedish Siri shortcut: **`"Hej Siri, rapportera skyddsvärda träd"`** (opens directly into `Röstguide`).
  - Guided voice interview covering mandatory fields only (`Artnamn`, `Stamomkrets`, `Trädstatus`, `Vitalitet` for living trees only, `Hålstadium`, `Åtgärdsbehov`) + optional **`"Vill du lägga till kommentar?"`**.
  - Global voice commands at every step: **`"Hoppa över"`**, **`"Nästa träd"`**, **`"Upprepa"`**, **`"Avsluta"`** — plus one-shot **Snabbdiktat** in Swedish or Polish.
- **3-Tier Artportalen `Lokalnamn` Resolution (Never Moves Tree Coordinates):**
  1. Nearby `lokalnamn` from loaded SLU tree records,
  2. Public read-only **SLU Artdatabanken SOS WFS** (`dataProviderId = 1`, 1,000 m radius around the selected tree point) with automatic stripping of trailing province suffixes (e.g. `, Hl`, `, Sk`) + offline cache,
  3. **SCB Municipality boundary fallback** (`data/municipalities.scb.geojson`, point-in-polygon).
  - Automatically picks the nearest locality for every newly locked GPS or tapped map point, with 1-tap candidate chips for quick overrides.
- **Complete Artportalen Tree Form & Live SST Validation:**
  - Shared local taxon list (`data/TaxonList.csv`, 77 Swedish tree taxa with scientific names and red-list badges `EN`/`CR`).
  - **Grunduppgifter** (core required fields) + collapsible **Ytterligare attribut** (all `data/form-values.json` project parameters: hole specification, mulm volume, characteristics 1–3, pollard branch diameter, 8× woody vegetation coverage, surroundings 1–3, land use, comments, co-observer).
  - Live **SST validation**: checks field-verifiable criteria for *särskilt skyddsvärda träd* — **Jätteträd** (circumference > 314 cm / diameter > 100 cm) and **Grovt hålträd** (circumference > 126 cm / diameter > 40 cm + visible cavity). Age (> 200 years) is intentionally not auto-checked.
- **Verified Artportalen Export (`Projekt: Skyddsvärda träd` v1.2, 50 columns):**
  - **1-tap Copy & Paste (TSV)** (`Kopiera & öppna Artportalen` → `https://www.artportalen.se/ImportSighting`) with **`WGS84`** default (Swedish decimal comma `,`), plus **`SWEREF 99 TM`** and **`RT90`**, pure numeric `Noggrannhet`, clean `Lokalnamn`, and built-in troubleshooting guide (`i`).
  - **`.xlsx` Workbook Export & Share** (`Observationer` + `Parametrar` sheets matching `docs/ap2_template_treeproject.xlsx`).
  - **GeoJSON** export and local JSON backup.

### Web App / PWA (`index.html`, `src/`, `styles/`)
- Cross-platform mobile-first web app powered by MapLibre GL JS + OpenStreetMap tiles, SLU ArcGIS layers, SCB municipality boundaries, `localStorage` drafts, SheetJS XLSX export, and GeoJSON export.
- Shares the exact same `data/TaxonList.csv`, `data/form-values.json`, `data/municipalities.scb.geojson`, and `data/existing-trees.sample.geojson` source files with the native iOS app.

---

## Documentation

- **User Manual (iOS + Web):** [docs/MANUAL.md](docs/MANUAL.md)
- **Known Issues & Limitations:** [docs/KNOWN_ISSUES.md](docs/KNOWN_ISSUES.md)
- **Troubleshooting Guide:** [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md)
- **Template & Mapping Analysis:** [docs/template-analysis.md](docs/template-analysis.md), [docs/artportalen-import.md](docs/artportalen-import.md), [docs/sst-validation.md](docs/sst-validation.md)

---

## Product Copy Block (for `perun.se`)

### Svenska (SV)
- **Namn:** Skyddsvärda Träd
- **Underrubrik:** Fältverktyg med röstguide och karta för inventering av särskilt skyddsvärda träd.
- **Beskrivning:** Gamla jätteträd och grova hålträd är livsviktiga miljöer för fåglar, fladdermöss, insekter, lavar och svampar. Med Skyddsvärda Träd ser du redan inrapporterade träd från SLU (Artportalen och f.d. Trädportalen) direkt på kartan, mäter stamomkrets med händerna fria via röstguiden (*"Hej Siri, rapportera skyddsvärda träd"*), får automatisk SST-kontroll och lokalförslag, och exporterar färdiga rader (kopiera/klistra in eller XLSX) för granskning och import i Artportalens projekt *Skyddsvärda träd*.

### English (EN)
- **Name:** Skyddsvärda Träd
- **Tagline:** Field app with hands-free voice guidance and map layers for surveying veteran trees.
- **Description:** Ancient and hollow trees are vital biodiversity sanctuaries for birds, bats, saproxylic insects, lichens, and fungi. Skyddsvärda Träd shows existing SLU tree records on the map, guides you hands-free through mandatory measurements while you hold a tape measure, checks veteran-tree criteria live, suggests nearby Artportalen localities automatically, and exports clean 50-column drafts (copy-paste TSV, XLSX, or GeoJSON) ready for review in Artportalen's *Projekt: Skyddsvärda träd*.

### Polski (PL)
- **Nazwa:** Skyddsvärda Träd
- **Podtytuł:** Aplikacja terenowa z asystentem głosowym i mapą do inwentaryzacji cennych drzew pomnikowych i dziuplastych.
- **Opis:** Sędziwe, grube i dziuplaste drzewa to kluczowe ostoje bioróżnorodności dla ptaków, nietoperzy, chrząszczy, porostów i grzybów. Skyddsvärda Träd pokazuje na mapie istniejące wpisy z warstw SLU (Artportalen i dawny Trädportalen), prowadzi głosowo przez obowiązkowe pomiary, gdy trzymasz taśmę mierniczą w obu rękach, automatycznie podpowiada najbliższy lokal, weryfikuje kryteria SST i przygotowuje gotowy eksport (TSV / XLSX / GeoJSON) do projektu *Skyddsvärda träd* w SLU Artportalen.

---

## Local Development

```bash
# Run Web PWA locally
python3 -m http.server 8000

# Run Stage A & C LiDAR geometry, slicing, LAS 1.2 & cache unit tests
cd ios/Packages/RSTLiDARCore && swift test

# Regenerate native iOS Xcode project (requires xcodegen)
cd ios && xcodegen generate
```

## License

MIT.
