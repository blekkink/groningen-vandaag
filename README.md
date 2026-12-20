# Vandaag in Groningen

Telefoon-app (PWA) die in een oogopslag laat zien wat er **vandaag** (en de komende dagen) te doen is in de stad
Groningen: voorstellingen, concerten, films, sport, lezingen, uitgaan, markten en sales. Alleen dingen waar je nog
heen kunt: **uitverkochte en geannuleerde dingen worden nooit getoond**, en dingen waarvan de beschikbaarheid niet te
controleren was zijn standaard verborgen (onderaan de lijst kun je ze alsnog tonen).

- `app/` – de app zelf (HTML/CSS/JS, werkt offline, installeerbaar op het beginscherm).
- `collector/` – de verzamelaar (Windows PowerShell 5.1). Haalt elke twee uur de agenda's op van podia, bioscopen,
  clubs, sportclubs, universiteit en stad, controleert de kaartverkoop, voegt dubbelingen samen en schrijft
  `app/data/events.json`.
- `collector/discover.ps1` – optionele **AI-zoekstap**: Claude zoekt eenmaal per dag op internet naar evenementen
  die de vaste bronnen missen en controleert ze op de officiele pagina. Deze vondsten krijgen in de app het label
  "AI-tip".
- `collector/state/` – werkbestanden van de verzamelaar (AI-vondsten, uitverkochte items van de vorige run);
  niet zichtbaar in de app.
- `toevoegen/` – eigen lijsten met extra evenementen, plekken en agenda-websites (zie *Zelf iets toevoegen*).
- `.github/workflows/collect.yml` – draait alles automatisch op GitHub en zet de app op GitHub Pages.

## Bronnen

| soort                  | bronnen (`collector/sources/`)                                                              |
|------------------------|---------------------------------------------------------------------------------------------|
| podia en concertzalen  | SPOT (Oosterpoort, Stadsschouwburg), Grand Theatre, MartiniPlaza, VERA, Simplon, Tumult, USVA |
| comedy, clubs, cafés   | Club Wicked, Paradigm, Kroeg van Klaas                                                      |
| kerken                 | Martinikerk, Der Aa-kerk                                                                    |
| film                   | Pathé Groningen (reserve: Biosagenda), Forum Groningen                                      |
| musea en lezingen      | Groninger Museum, Forum, RUG (met Universiteitsmuseum), Studium Generale, Hanze (met Prins Claus Conservatorium en Minerva) |
| sport                  | FC Groningen, Donar, Lycurgus, GIJS, Sportcentrum Kardinge (zwemmen, schaatsen)             |
| markten en winkelen    | weekmarkten (gemeente Groningen), koopavonden binnenstad (Groningen City Club)              |
| verzamelagenda's       | VisitGroningen (exposities, stadswandelingen, cafés en de rest van de stad), Eventbrite      |

Bij elke bron controleert de verzamelaar de kaartverkoop (eigen ticketshop, Stager, Fever, Weeztix, Ticketmatic
e.d.). Wat geen eigen bron heeft, komt via VisitGroningen of de AI-zoekstap binnen. Geen eigen bron (de site
blokkeert automatische bezoekers of er is geen bruikbare agenda): Graanfabriek, OOST, evenementen op pleinen en
het Suikerterrein, grote sales.

**Pathé op GitHub.** pathe.nl weigert verzoeken van de servers van GitHub (HTTP 403); vanaf een gewone pc werkt
het wel. Die blokkade wordt niet omzeild. Daarom is er de reservebron `pathe-biosagenda`: de speeltijden van
Pathé Groningen via biosagenda.nl, met per voorstelling de boekingslink van Pathé. Biosagenda zegt niets over
uitverkochte voorstellingen, dus deze films staan op "niet te controleren" en zijn in de app standaard verborgen
(zichtbaar met het vinkje onderaan; keuze Alex, 20-12-2026). De reserve telt alleen mee als de bron `pathe` in
dezelfde run faalt (`FallbackFor` in `$Source`). Biosagenda heeft de tijden meestal tot en met woensdag; de nieuwe
filmweek (vanaf donderdag) komt er later bij. Eventbrite weigert GitHub ook (HTTP 405); daar is geen reserve voor.

## Eenmalig online zetten

1. Maak op GitHub een nieuwe **openbare** repository, bijvoorbeeld `groningen-vandaag` (zonder README).
2. Kies *uploading an existing file* en sleep **alle mappen en bestanden** uit de map `GroningenVandaag` erin
   (ook de map `.github`; de map `collector/out` hoeft niet). Klik op *Commit changes*.
3. *Settings > Pages > Build and deployment > Source*: kies **GitHub Actions**.
4. Optioneel, voor de AI-zoekstap: *Settings > Secrets and variables > Actions > New repository secret* met de naam
   `ANTHROPIC_API_KEY` en je API-sleutel van console.anthropic.com. Wil je een goedkoper model, maak dan onder
   *Variables* een variabele `GV_MODEL` met de waarde `claude-haiku-5-5`.
5. *Actions > Agenda verzamelen > Run workflow*. Na ongeveer tien minuten staat de app op
   `https://<jouw-gebruikersnaam>.github.io/groningen-vandaag/`.
6. Op de iPhone: open die link in Safari, tik op de deelknop en kies **Zet op beginscherm**.

Daarna draait de verzamelaar vanzelf elke twee uur (06:00 tot middernacht) en na elke upload naar de repository.
De nieuwe gegevens worden telkens in de repository opgeslagen; daardoor blijft de planning ook actief
(GitHub zet geplande taken in repositories zonder activiteit na 60 dagen stil).

## Kosten

- GitHub (Actions en Pages): gratis voor een openbare repository.
- AI-zoekstap: alleen als `ANTHROPIC_API_KEY` is ingesteld, hooguit een keer per dag. Met het standaardmodel
  Claude Opus 5.5 naar schatting 1 a 2 dollar per dag; met `GV_MODEL = claude-haiku-5-5` ongeveer 0,20 dollar per
  dag. De werkelijke kosten per run staan in het logboek van de workflow. Als Claude een verzoek weigert, schakelt
  de API automatisch over op een ander model (server-side fallback).

## Lokaal testen (Windows)

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File collector\collect.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File tools\serve.ps1
```

Open daarna http://localhost:8766/app/ . Een enkele bron testen:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File collector\test-source.ps1 -Id spot
```

## Zelf iets toevoegen

Nieuwe evenementen, plekken en agenda-websites worden aan de **achterkant** toegevoegd, in de lijsten in
`toevoegen/`. De app zelf heeft geen toevoegknop: iedereen ziet dezelfde app. Na de volgende verzamelronde staat
het nieuwe item voor iedereen in de app, met dezelfde controle op beschikbaarheid als de vaste bronnen.

| lijst                       | voor                                                         | wordt in de app            |
|-----------------------------|--------------------------------------------------------------|----------------------------|
| `toevoegen/evenementen.csv` | iets op een datum, eenmalig of terugkerend (elke week, ...)  | een item per keer          |
| `toevoegen/plekken.csv`     | iets zonder datum met openingstijden (ijsbaan, klimhal)      | een dagitem per open dag   |
| `toevoegen/websites.csv`    | een agenda-website met iCal of schema.org-gegevens           | een extra bron             |

Zo gaat het:

1. Vraag het in Claude Code, bijvoorbeeld *"Voeg de kerstmarkt op de Vismarkt toe"* of *"Voeg de agenda van
   <website> toe"*. Claude zoekt de gegevens op, controleert ze met `collector/toevoegen.ps1` (welke dagen, wat de
   ticketpagina over de beschikbaarheid zegt) en zet ze in de juiste lijst. De vaste werkwijze staat in `CLAUDE.md`.
2. Upload het gewijzigde bestand uit `toevoegen/` naar dezelfde map in de GitHub-repository (*Add file > Upload
   files*). Die upload start de verzamelaar; een paar minuten later staat het in de app.

Kan een website niet met de algemene lezer (geen iCal en geen schema.org-gegevens), dan schrijft Claude er een eigen
bron voor (zie hieronder). Websites die automatisch lezen verbieden (`robots.txt`) worden overgeslagen. Iets
tijdelijk uitzetten: zet in de kolom `aan` het woord `nee`. De kolommen staan in `toevoegen/README.md`.

## Een bron toevoegen

Maak `collector/sources/<id>.ps1` (alleen ASCII-tekens, anders leest Windows PowerShell 5.1 het verkeerd):

```powershell
$Source = @{ Id = 'voorbeeld'; Name = 'Voorbeeldpodium'; Url = 'https://example.org/agenda'; Priority = 10 }

function Get-SourceEvents {
  param([datetime]$From, [datetime]$To)
  $html = Invoke-Fetch -Url $Source.Url
  # ... evenementen zoeken en per stuk:
  New-Event -Title 'Titel' -Start $start -Venue 'Voorbeeldpodium' -Category muziek `
    -Availability available -Url $url -TicketUrl $ticketUrl -Price 'EUR 15'
}
```

Hulpfuncties staan in `collector/lib.ps1` (ophalen, JSON-LD, datums, prijzen, beschikbaarheid uit tekst).
Prioriteit: 10 = eigen site van de locatie en de eigen lijsten, 8 = website uit `toevoegen/websites.csv`,
5 = ticketplatform, 1 = verzamelagenda. Bij dubbelingen wint de hoogste prioriteit.

### Beschikbaarheid

| waarde      | betekenis                                         | in de app                     |
|-------------|---------------------------------------------------|-------------------------------|
| `available` | kaarten/aanmelding open                           | Kaarten beschikbaar           |
| `limited`   | laatste kaarten                                   | Laatste kaarten               |
| `walkin`    | vrij toegankelijk, geen kaartje nodig             | Vrij toegankelijk             |
| `unknown`   | niet te controleren                               | standaard verborgen           |
| `soldout`   | uitverkocht                                       | nooit getoond                 |
| `cancelled` | geannuleerd of verplaatst                         | nooit getoond                 |

## Ontwerp en lettertypes

Ontwerp "Stadsagenda" (optie A): witte kop met de dag in grote hoofdletters, een groene band zoals de stadsvlag,
dagtabs, categoriefilters en een agenda per dagdeel (Nu en zo meteen, dagdelen, films samengevat, Zelf actief,
Hele dag).

De typografie volgt visitgroningen.nl: daar Groningenfont voor koppen (altijd HOOFDLETTERS) en TT Norms voor al
het andere. Die lettertypes zijn niet vrij te gebruiken, dus de app gebruikt gratis lookalikes (SIL Open Font
License, bestanden en licenties in `app/fonts/`):

- **Saira** (dikte 550, 104% breed) in plaats van Groningenfont: de dagtitel en de sectiekoppen.
- **Gantari** (diktes 350/520/660 = TT Norms 400/500/700) in plaats van TT Norms: al het andere.

Elke tekst in de app heeft een vaste rol met de maten van visitgroningen.nl; de tabel staat bovenin
`app/css/app.css` (blok *TYPOGRAFIE*). Nieuwe tekst in de app? Geef hem een van die rollen, geen eigen maat.
Echte lettertypes later (licentie TT Norms, toestemming Marketing Groningen voor Groningenfont)? Alleen de
`@font-face`-regels en de variabelen `--font-*` en `--w-*` in `app.css` aanpassen.

## Versies

Verhoog bij elke wijziging aan de app `APP_VERSION` in `app/js/app.js` en `VERSION` in `app/sw.js`; telefoons
krijgen dan de melding "Er is een nieuwe versie van de app". Nieuwe bestanden die offline moeten werken (zoals
lettertypes) ook in de lijst `ASSETS` in `app/sw.js` zetten.
