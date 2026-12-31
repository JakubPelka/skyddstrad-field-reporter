# Skyddsvärda Träd — User Manual (iOS v0.1.0 build 5 & Web PWA)

Skyddsvärda Träd helps you locate, measure, and document **särskilt skyddsvärda träd** in the field and prepare clean drafts for manual import into **SLU Artportalen (`Projekt: Skyddsvärda träd`)**.

---

## 1. Initial Setup (iOS App)

1. **Open Skyddsvärda Träd once** after installing so iOS registers the Siri shortcut (`"Rapportera Skyddsvärda Träd"`).
2. **Allow permissions** when prompted:
   - **Location (While Using)** — for field GPS positioning and nearby locality suggestions.
   - **Microphone & Speech Recognition** — optional, required only if you use **Röstguide** or **Snabbdiktat**.
3. **Check coordinate system:** Open **Inställningar → Artportalen Export** and ensure **Koordinatsystem** matches your **Artportalen → Mina sidor → Min profil → Koordinatsystem**:
   - **`WGS84`** (default — uses Swedish decimal comma `,` in TSV copy/paste),
   - **`SWEREF 99 TM`**,
   - **`RT90`**.

---

## 2. Field Workflow A — Hands-Free Voice Dialogue (`Röstguide`)

Ideal when holding a tape measure around a tree trunk, wearing gloves in cold/wet weather, or recording multiple trees in a row:

1. **Start `Röstguide`:**
   - Say **`"Hej Siri, rapportera skyddsvärda träd"`** (with Swedish Siri), **or**
   - Tap **`Röstguide (dialog)`** on the **Fält** tab.
2. The app immediately locks a fresh GPS fix and looks up the nearest `Lokalnamn` in the background while asking the first question.
3. Answer each mandatory question naturally (in Swedish or Polish, depending on **Inställningar → Dikteringsspråk**):
   1. **`"Vilket trädslag?"`** — e.g. *"Skogsek"*, *"Ask"*, *"Bok"*, *"Skogslind"* (bonus: saying *"Skogsek 350"* fills both species and circumference!).
   2. **`"Stamomkrets i centimeter?"`** — e.g. *"350"* or *"trehundrafemtio"*.
   3. **`"Trädstatus? Levande, dött stående eller dött liggande?"`**
   4. *(Only asked when status is `Levande`)* **`"Vitalitet i procent?"`** — e.g. *"80"*.
   5. **`"Hålstadium? Inga hål, under 10, 10 till 19, 20 till 29 eller över 30?"`**
   6. **`"Åtgärdsbehov? Akut, snart, framtida eller inget?"`**
   7. **`"Vill du lägga till kommentar?"`** — say *"Nej"* / *"Inget"* to skip, or speak a public note.
4. **Global voice commands available at every step:**
   - **`"Hoppa över"`** (*Skippa / Pomiń*) — skips the current parameter and moves to the next question.
   - **`"Nästa träd"`** (*Następne drzewo*) — saves the current tree immediately (announcing species, circumference, SST status, and locality) and starts a new GPS lock + dialogue for the next tree.
   - **`"Upprepa"`** (*Powtórz*) — repeats the current prompt.
   - **`"Avsluta"`** (*Stopp / Koniec*) — saves any entered data and exits the voice guide.
5. Large **`Hoppa över`** and **`Nästa träd`** buttons are also available at the bottom of the screen if wind interferes with speech recognition.

---

## 3. Field Workflow B — Interactive Map & Manual Form

On the **Fält** tab:
1. **Load existing SLU trees:** Tap **`Ladda SLU-trädposter`** to fetch known trees in the current map area from SLU's public ArcGIS layers:
   - **Green dots:** `SLU Skyddsvärda träd – Artportalen`
   - **Orange dots:** `SLU Skyddsvärda träd – f.d. Trädportalen`
   - Tap any dot to view previously recorded details (date, circumference, status, hollow stage, locality) and optionally tap **Använd denna punkt & lokalnamn**.
2. **Set the tree position:**
   - Tap **`Lås GPS som träd`** to lock your current fresh GPS position (writes GPS accuracy into `Noggrannhet`), **or**
   - Tap **anywhere on the map** (even far from your current location) to place the red tree marker.
   - Continuous tracking (**`GPS på`** / **`Stoppa GPS`**) updates your blue user dot without overwriting a locked tree point.
   - If micro-snapping is enabled (`Inställningar`), points within **5 m** of a loaded SLU tree snap cleanly to that tree. Any existing tree or draft within **20 m** triggers a yellow duplicate warning.
3. **Locality (`Lokalnamn`):**
   - Automatically selects the nearest locality calculated from the **selected tree point** (1: nearby SLU tree records → 2: SLU SOS WFS within 1 km → 3: SCB municipality fallback).
   - Tap any suggestion chip below `Lokalnamn` to switch, or type/edit manually.
4. **Fill `Grunduppgifter` (or use `Snabbdiktat`):**
   - Tap **Artnamn** to search the 77-species `TaxonList.csv` (by Swedish or scientific name; red-listed taxa show `EN`/`CR` badges).
   - Enter circumference (`Stamomkrets`), `Vitalitet (%)`, `Trädstatus`, `Hålstadium`, `Åtgärdsbehov`, and date.
   - Check the live **SST-kontroll** banner:
     - **Jätteträd:** circumference > 314 cm (diameter > 100 cm)
     - **Grovt hålträd:** circumference > 126 cm (diameter > 40 cm) + developed cavity
   - Expand **Ytterligare attribut** if you want to record mulm volume, hole placement, characteristics, pollard branch diameter, woody vegetation coverage, surroundings, land use, comments, or co-observer.
5. Tap **`Spara utkast`** — the tree is saved locally and the form resets & unlocks for the next tree.

---

## 4. Exporting to SLU Artportalen (`Projekt: Skyddsvärda träd`)

Open the **Utkast** tab (tap any draft to edit, swipe left to delete):

### Option 1 — 1-Tap Copy & Paste (TSV)
1. Tap the **Clipboard icon** in the top-right corner.
2. Confirm **Koordinatsystem** (`WGS84` default, `SWEREF 99 TM`, or `RT90`) matches **Artportalen → Mina sidor → Min profil**. Tap **`i`** for the troubleshooting checklist.
3. Keep **Inkludera rubrikrad (50 kolumner)** ON.
4. Tap **`Kopiera & öppna Artportalen`** → paste into the box on `https://www.artportalen.se/ImportSighting`.
5. **Important:** Select **`Projekt: Skyddsvärda träd`** in the **Projekt** dropdown below the paste box so Artportalen recognizes all tree-project parameter columns!
6. Click **Importera**, review every row, and publish in Artportalen.

### Option 2 — `.xlsx` or `.geojson` File Export
- Tap the **Share icon** in **Utkast** → choose:
  - **Exportera / Dela XLSX** — generates a 50-column workbook (`Observationer` + `Parametrar` sheets matching `docs/ap2_template_treeproject.xlsx`), or
  - **Exportera / Dela GeoJSON** — exports a standard GeoJSON FeatureCollection for QGIS or backup.

---

## 5. Web PWA Usage

Open `https://jakubpelka.github.io/skyddstrad-field-reporter/` in Safari or Chrome on mobile/desktop. The web app provides MapLibre GL JS mapping, SLU ArcGIS layers, SCB municipality fallback, SST validation, localStorage drafts, and XLSX/GeoJSON export without installing a native app.
