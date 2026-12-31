# Skyddsvärda Träd — Troubleshooting Guide (iOS v0.1.0 build 5)

## 1. Artportalen Import Issues (`ImportSighting`)

### Symptom: `Ogiltigt värde: ej ett decimaltal` or `Fältet är obligatoriskt` on `Fyndplats`
**Cause:** The coordinate system selected in **Skyddsvärda Träd** does not match your Artportalen profile.
**Fix:**
1. Open **Artportalen → Mina sidor → Min profil → Koordinatsystem**.
2. Match the exact system in Skyddsvärda Träd's Copy/Paste sheet or **Inställningar**:
   - **Geographic (WGS 84)** → **`WGS84`** (default, uses Swedish decimal comma `,`, e.g. `13,133195`).
   - **SWEREF 99 TM** → **`SWEREF 99 TM`**.
   - **RT90** → **`RT90`**.
3. Keep **Inkludera rubrikrad (50 kolumner)** enabled when pasting.

### Symptom: Tree parameters (`Trädstatus`, `Stamomkrets (cm)`, `Hålstadium`, `Åtgärdsbehov`) are ignored or flagged as unknown columns
**Cause:** The project dropdown on `artportalen.se/ImportSighting` was left blank.
**Fix:** Below the paste box on Artportalen's *Importera fynd* page, select **`Projekt: Skyddsvärda träd`** before clicking **Importera**.

---

## 2. Siri & Voice Guide (`Röstguide`) Issues

### Symptom: `"Hej Siri, rapportera skyddsvärda träd"` does not open the app
**Fix:**
1. Confirm iOS Siri language is set to **Svenska (Sverige)**.
2. Open **Skyddsvärda Träd** once after installing/updating so iOS indexes its App Shortcuts.
3. Also test *"Hej Siri, rapportera i Skyddsvärda Träd"* or *"Hej Siri, starta röstguide i Skyddsvärda Träd"*.
4. Check that your iPhone is unlocked (the guided visual dialogue opens the app on screen).

### Symptom: Voice guide mishears species or circumference in wind
**Fix:**
- Use AirPods or a wired/Bluetooth headset in windy forests — `Röstguide` automatically routes both TTS questions and microphone input via Bluetooth HFP.
- Speak clearly after the question finishes and the red pulsing microphone icon appears.
- Use **`"Upprepa"`** to re-answer, **`"Hoppa över"`** (or the on-screen button) to skip a tricky field, and edit it later in **Utkast**.
- Check **Inställningar → Dikteringsspråk** (`Svenska` vs `Polski`) matches the language you speak.

---

## 3. Map, GPS & Locality Issues

### Symptom: Existing SLU trees don't appear on the map
**Fix:**
1. Zoom in to your field area and tap **`Ladda SLU-trädposter`** (layers are fetched on demand rather than on every pan to save mobile data).
2. Verify mobile data / Wi-Fi connectivity — SLU's public ArcGIS FeatureServer requires an active internet connection.

### Symptom: Tapped a point on the map, but want a different `Lokalnamn`
**Fix:**
- Tapping any point on the map (or locking GPS) automatically computes distances from **that tree point** and fills the nearest candidate.
- Swipe the suggestion chips directly underneath `Lokalnamn` to pick another nearby tree locality, SLU SOS locality, or the SCB municipality fallback (`…s kommun`), or type any valid Artportalen locality name manually.
- If a remote forest point has no SLU observations within 1 km, the app automatically falls back to the SCB municipality name for that exact point.

### Symptom: Cannot save a draft (`Saknade obligatoriska fält`)
**Fix:**
- Check that all starred **Grunduppgifter** are filled (`Artnamn`, `Lokalnamn`, locked GPS/map position, `Noggrannhet`, `Stamomkrets`, `Trädstatus`, `Vitalitet %` if living, `Hålstadium`, `Åtgärdsbehov`, `Observationsdatum`).
- If you want to save an old veteran tree that qualifies by age (> 200 years) rather than stem circumference, make sure **Inställningar → Kräv uppfyllt SST-kriterium vid sparning** is turned **OFF**.
