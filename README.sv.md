[English](README.md) · **Svenska**

# Libris Catalogue Import

Ett Koha-plugin som håller din katalog i takt med Kungliga bibliotekets [Libris](https://libris.kb.se) genom att importera nya och ändrade bibliografiska poster varje natt.

Pluginet använder [MARC21-exportens API](https://libris.kb.se/api/docs/en/reference/marc21/) från Libris: Libris exporterar sina poster, och det här pluginet importerar dem till Koha. Varje körning hämtar från Libris allt som ändrats sedan den senaste lyckade körningen, lägger det som en vanlig importbatch i Koha (staging) och committar den, om du vill. Eftersom allt går via importbatchar gäller dina **matchningsregler, överlagringsåtgärder (overlay), exemplaråtgärder och MARC-modifieringsmallar** via en Koha-*importprofil*.

Två profiler är inblandade, och de är olika saker: **Libris exportprofil** talar om för Libris vilka poster du ska få (anges i pluginets konfiguration), och **Kohas importprofil** talar om för Koha vad som ska hända med posterna när de kommer (matchning, overlay- och exemplaråtgärder, MARC-modifieringsmall).

Pluginet hanterar bara katalogposter, och bara import från Libris till Koha. Att skicka poster åt andra hållet vore ett separat plugin. Andra Libris-tjänster (fjärrlån, låntagare med mera) ligger medvetet utanför och skulle bli egna plugin.

> Pluginets sidor finns på engelska och svenska och följer den språkinställning den inloggade personalen har i Koha. Namn på menyer och knappar i Koha anges nedan på engelska. Meddelanden i körningsloggen förblir på engelska.

## Installation och inställning

1. Skapa en importprofil med de matchningsregler och overlay-/no-match-/exemplaråtgärder du vill ha. Koha har ännu ingen hanteringssida för profiler (se [bug 30800](https://bugs.koha-community.org/bugzilla3/show_bug.cgi?id=30800)): gå till Tools → Stage MARC records for import, välj dina alternativ och använd *Save profile*.
2. Installera pluginet och aktivera plugin-cronjobbet (`plugins_nightly` i din crontab; se Kohas dokumentation om plugin).
3. Plugin → Configure:
   - Välj importprofil (sidan visar sedan vad den innehåller: matchningsregel, overlay-/no-match-/exemplaråtgärder och MARC-modifieringsmall).
   - **Ange dina Libris-sigel på raden `locations=` i Libris exportprofil.** Det här är den enda inställning du måste ändra: den talar om för Libris vems poster som ska skickas, och är förifylld med `CHANGEME`, vilket pluginet vägrar köra med. De övriga alternativen i Libris exportprofil beskrivs i [Libris dokumentation för MARC21-export](https://libris.kb.se/api/docs/en/reference/marc21/) (på engelska).

   API-adressen är förifylld med Libris produktionsadress, så du behöver inte leta upp den; den går bara att ändra om Libris skulle flytta den.
4. Låt **auto-commit vara avstängt** de första körningarna, så att varje batch ligger kvar i staging för granskning innan något ändras i din katalog.
5. Använd **Run now** på pluginets verktygssida för en första körning och kontrollera den stagade batchen. Körningen läggs i kö som ett bakgrundsjobb i Koha (Koha-workern, `koha-worker`, måste vara igång) eftersom Libris kan behöva flera minuter för att förbereda en stor mängd poster; resultatet visas under Recent runs när det är klart. Bara en körning kan vara aktiv åt gången.

## Så fungerar det

- Första körningen hämtar de senaste 20 dagarnas ändringar: Libris avvisar förfrågningar som går längre tillbaka än 3 veckor, eftersom API:et är till för att hålla sig uppdaterad, inte för fullständiga uttag. **För att läsa in din befintliga katalog, be Libris kundservice om en fullständig dump** och importera den separat. Om nattliga körningar uppehåller sig i mer än 3 veckor börjar nästa körning om från 20 dagar tillbaka och loggas som `partial`, eftersom ändringarna under uppehållet inte går att hämta.
- `from` är slutet på den föregående lyckade körningen; `until` är nu (UTC). Markören flyttas fram först när staging lyckats, så en misslyckad körning görs om från samma punkt. Libris drar själva bort en sekund från `from`, så håll serverklockan synkad mot NTP.
- Borttagna poster kommer som en lista med ID:n efter MARC-datan (`deleted=append`). Pluginet matchar dem mot Koha-poster på **fält 001** och antingen loggar eller raderar dem. En post som fortfarande har exemplar raderas aldrig.
- Stagade batchar följer Kohas vanliga arbetsflöde. Låt auto-commit vara avstängt om en katalogisatör ska granska varje natts batch.

## Kända begränsningar

- Matchningen av borttagningar förutsätter att de ID:n Libris listar är de värden som finns i 001. Detta behöver bekräftas mot skarpa data.
- Endast bibliografiska poster; auktoritetsposter och bestånd (holdings) importeras inte.
- Uppslagning på 001 är en databassökning per borttaget ID, så det är avsett för nattliga volymer, inte massborttagning.
- Borttagningar hanteras av pluginet eftersom Kohas stage/commit-kod inte agerar på en borttagningsflagga (`d`) i MARC-leadern. Gjorde den det skulle ID-listan inte behövas.

## Utveckling

```bash
export KOHA_PLUGIN_DIR=$(pwd) && prove t/
npm run release:patch   # höj version, tagga, pusha (CI bygger .kpz)
```

## Licens

Det här pluginet är licensierat under GNU Affero General Public License v3.0 eller senare (`AGPL-3.0-or-later`). Se [LICENSE](LICENSE).

<!-- Translated from README.md at v0.3.6. When README.md changes, update this file to match and bump the version in this comment. -->
