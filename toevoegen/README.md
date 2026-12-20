# toevoegen/ – eigen lijsten

Extra evenementen, plekken en agenda-websites voor de app. De verzamelaar leest deze lijsten bij elke ronde; wat
erin staat, ziet iedereen in de app. Toevoegen gaat via Claude Code (zie `../CLAUDE.md`) met
`collector/toevoegen.ps1`; met de hand bewerken mag ook (Excel of Kladblok).

Opmaak: CSV met `;` als scheidingsteken (Excel opent het zo goed), eerste regel = kolomnamen. Lege regels en regels
die met `#` beginnen tellen niet mee. Kolom `aan`: leeg = meedoen, `nee` = tijdelijk uit.

## evenementen.csv – iets op een datum

| kolom             | voorbeeld                     | toelichting                                                        |
|-------------------|-------------------------------|--------------------------------------------------------------------|
| `titel` *         | Kerstconcert                  |                                                                    |
| `datum` *         | 2026-12-24 of 24-12-2026      | de (eerste) dag                                                    |
| `begintijd`       | 20:00                         | leeg = hele dag                                                    |
| `eindtijd`        | 22:30                         | eerder dan de begintijd = de volgende dag                          |
| `herhaling`       | elke week                     | leeg/eenmalig, elke dag, elke week, elke twee weken                |
| `tot_datum`       | 2027-03-31                    | met herhaling: laatste keer; zonder: laatste dag van een meerdaags evenement (één doorlopend item) |
| `locatie` *       | Martinikerk                   | naam zoals in de app (of `adres`)                                  |
| `adres`           | Martinikerkhof 3              |                                                                    |
| `categorie`       | Muziek                        | zoals in de app: Muziek, Theater, Comedy, Film, Sport, Lezingen, Uitgaan, Markt & events, Exposities, Workshops, Familie, Zelf actief, Winkelen, Overig |
| `subcategorie`    | Klassiek                      | vrije tekst                                                        |
| `prijs`           | 12,50 / gratis / vanaf 10     | een bedrag krijgt vanzelf het euroteken                            |
| `beschikbaarheid` | (leeg)                        | leeg = controleer de ticketlink; of: kaarten beschikbaar, laatste kaarten, vrij toegankelijk, uitverkocht, geannuleerd |
| `link`            | https://…                     | infopagina                                                         |
| `ticketlink`      | https://…                     | kaartverkoop; wordt elke ronde gecontroleerd                       |
| `afbeelding`      | https://…                     |                                                                    |
| `omschrijving`    | Twee zinnen.                  |                                                                    |
| `aan`             | (leeg) / nee                  |                                                                    |

Beschikbaarheid: uitverkocht of geannuleerd op de ticketpagina wint altijd van wat in de lijst staat. Staat er
niets en zegt de pagina niets, dan wordt het "vrij toegankelijk" bij gratis, anders "onbekend" (standaard
verborgen in de app).

## plekken.csv – iets zonder datum, met openingstijden

`naam`*, `locatie`*, `adres`, `categorie` (standaard Zelf actief), `subcategorie`, `prijs`, `beschikbaarheid`
(standaard vrij toegankelijk), `link`, `ticketlink`, `omschrijving`, dan per dag `maandag` … `zondag` met
openingstijden (`10-17`, `10:00-22:00`, `open` of `dicht`; alle dagen leeg = elke dag open), `vanaf` en `tot`
voor een seizoen (zonder jaartal elk jaar, bijv. 1-11 en 31-3), `gesloten_op` (losse dagen, bijv.
`25-12 26-12 1-1`) en `aan`. In de app: elke open dag een item onder "Hele dag" met de tijden van die dag.

## websites.csv – een agenda die de app zelf leest

`naam`*, `url`* (agendapagina of .ics-link), `soort` (leeg = automatisch, `ical` of `jsonld`), `locatie` en
`adres` (als een evenement zelf geen plek noemt), `categorie` (leeg = per evenement bepaald), `beschikbaarheid`
(wat geldt als de site niets over kaarten zegt) en `aan`. Werkt bij sites met een iCal-agenda of met
schema.org-gegevens op de agenda- of evenementpagina's, en alleen als `robots.txt` automatisch lezen toestaat.
Elke regel wordt een eigen bron (`web-<naam>`) in het bronnenoverzicht van de app.
