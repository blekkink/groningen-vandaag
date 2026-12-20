# Vandaag in Groningen – werkafspraken voor Claude Code

## Iets toevoegen aan de app (evenement, plek, locatie, website)

Toevoegen gebeurt alleen aan de achterkant, in de lijsten in `toevoegen/`. De app heeft geen toevoegknop en is
voor iedereen gelijk. Als Alex vraagt iets toe te voegen:

1. **Uitzoeken.** Zoek de officiele pagina van het evenement of de plek: datum en tijden, locatie en adres,
   prijs, ticketlink, openingstijden. Alleen wat echt te doen en te boeken is in de stad Groningen (gemeente,
   incl. Haren en Ten Boer). Bij twijfel over een gegeven: vragen, niet gokken.
2. **Kiezen.** Eenmalig of terugkerend op een datum: `-Soort evenement`. Zonder datum, met openingstijden
   (ijsbaan, klimhal, escape room): `-Soort plek`. Een hele agenda van een locatie: eerst `-Soort website`
   proberen; vindt die niets (geen iCal en geen schema.org-gegevens), dan een eigen bron schrijven in
   `collector/sources/<id>.ps1` (zie README, *Een bron toevoegen*; altijd robots.txt controleren).
   Staat het al in een vaste bron (zie README, *Bronnen*)? Dan niet dubbel toevoegen.
3. **Controleren** met `-Controleer` (voegt nog niets toe), vanuit de map `GroningenVandaag`:
   ```
   powershell -NoProfile -ExecutionPolicy Bypass -File collector\toevoegen.ps1 -Soort evenement -Titel '...' -Datum 24-12-2026 -Begintijd 20:00 -Locatie '...' -Categorie Muziek -Ticketlink https://... -Controleer
   ```
   Het script meldt fouten, of het er al in staat, op welke dagen het in de app komt en wat de ticketpagina over
   de beschikbaarheid zegt. Beschikbaarheid "onbekend" wordt in de app verborgen: zoek dan een controleerbare
   ticketlink of geef `-Beschikbaarheid` alleen als dat vaststaat (bijv. "vrij toegankelijk" bij vrije inloop).
4. **Toevoegen**: hetzelfde commando zonder `-Controleer`. Exitcode 0 = goed, 1 = fout, 2 = stond er al in.
5. **Melden**: welk bestand is veranderd (`toevoegen/evenementen.csv`, `plekken.csv` of `websites.csv`, of een
   nieuwe bron in `collector/sources/`). Alex uploadt dat bestand zelf naar dezelfde map in de GitHub-repository;
   die upload start de verzamelaar en daarna staat het voor iedereen in de app.

Wijzigen of uitzetten: de regel in het CSV-bestand aanpassen (kolom `aan` = `nee` zet hem uit). Een regel
verwijderen alleen na toestemming van Alex. Kolommen: `toevoegen/README.md`.

## Vaste regels

- Uitverkochte en geannuleerde dingen komen nooit in de app; beschikbaarheid altijd laten controleren.
- Bronnen alleen lezen: niets in een winkelmand, niets reserveren. Geen botblokkades omzeilen, robots.txt volgen.
- `.ps1`-bestanden alleen ASCII (euroteken als `[char]0x20AC`); Windows PowerShell 5.1.
- Online zetten (GitHub) doet Alex zelf.
