[English](README.md) · **Svenska**

# Libris Catalogue Import

Ett Koha-plugin som håller din katalog i takt med Kungliga bibliotekets [Libris](https://libris.kb.se) genom att importera nya och ändrade bibliografiska poster varje natt.

Pluginet använder [MARC21-exportens API](https://libris.kb.se/api/docs/en/reference/marc21/) från Libris: Libris exporterar sina poster, och det här pluginet importerar dem till Koha. Varje körning hämtar från Libris allt som ändrats sedan den senaste lyckade körningen, lägger det som en vanlig importbatch i Koha (staging) och committar den, om du vill. Eftersom allt går via importbatchar gäller dina **matchningsregler, överlagringsåtgärder (overlay), exemplaråtgärder och MARC-modifieringsmallar** via en Koha-*importprofil*.

Två profiler är inblandade, och de är olika saker: **Libris exportprofil** talar om för Libris vilka poster du ska få (anges i pluginets konfiguration), och **Kohas importprofil** talar om för Koha vad som ska hända med posterna när de kommer (matchning, overlay- och exemplaråtgärder, MARC-modifieringsmall).

![Pluginets konfigurationssida: Libris-anslutningen och exportprofilen, hur borttagna poster hanteras och den valda Koha-importprofilen med sin matchningsregel och MARC-modifieringsmall](docs/images/configure.png)

*Konfigurationssidan (visas här på engelska), med den valda importprofilens matchningsregel och modifieringsmall.*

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
6. Efter ändrade inställningar, särskilt importprofilen, behåller poster som redan hämtats det gamla beteendet tills Libris ändrar dem igen. Konfigurationssidan erbjuder att hämta om de senaste 20 dagarna när du sparat ändrade inställningar, och verktygssidan har **Re-fetch the last N days** (1 till 20) för samma syfte när som helst. Libris tillhandahåller högst 20 dagar bakåt, så för äldre poster ber du Libris kundtjänst om en fullständig dump.

## Så fungerar det

- Första körningen hämtar de senaste 20 dagarnas ändringar: Libris avvisar förfrågningar som går längre tillbaka än 3 veckor, eftersom API:et är till för att hålla sig uppdaterad, inte för fullständiga uttag. **För att läsa in din befintliga katalog, be Libris kundservice om en fullständig dump** och importera den separat. Om nattliga körningar uppehåller sig i mer än 3 veckor börjar nästa körning om från 20 dagar tillbaka och loggas som `partial`, eftersom ändringarna under uppehållet inte går att hämta.
- `from` är slutet på den föregående lyckade körningen; `until` är nu (UTC). Markören flyttas fram först när staging lyckats, så en misslyckad körning görs om från samma punkt. Libris drar själva bort en sekund från `from`, så håll serverklockan synkad mot NTP.
- **Fält att behålla när en post uppdateras** (valfritt, i pluginets konfiguration) anger fältnummer som 942 som innehåller lokala data. När en stagad post ska ersätta en befintlig kopierar pluginet de fälten från den befintliga posten till den stagade posten (och slänger de som den inkommande posten har), så att du ser resultatet när du granskar batchen. Det gäller bara det här pluginets batchar och bara när profilens overlay-åtgärd är *replace*. Kohas egna MARC-overlayregler gäller också vid commit, men de gäller hela installationen och kan inte begränsas till det här pluginet.
- Borttagna poster kommer som en lista med ID:n efter MARC-datan (`deleted=append`). Pluginet matchar dem mot Koha-poster på **fält 001** och antingen loggar eller raderar dem. En post som fortfarande har exemplar raderas aldrig.
- Stagade batchar följer Kohas vanliga arbetsflöde. Låt auto-commit vara avstängt om en katalogisatör ska granska varje natts batch.

## Kända begränsningar

- Matchningen av borttagningar förutsätter att de ID:n Libris listar är de värden som finns i 001. Detta behöver bekräftas mot skarpa data.
- Endast bibliografiska poster; auktoritetsposter och bestånd (holdings) importeras inte.
- Uppslagning på 001 är en databassökning per borttaget ID, så det är avsett för nattliga volymer, inte massborttagning.
- Borttagningar hanteras av pluginet eftersom Kohas stage/commit-kod inte agerar på en borttagningsflagga (`d`) i MARC-leadern. Gjorde den det skulle ID-listan inte behövas.

## Byta från ftp2koha

Om du i dag använder skriptet `ftp2koha.pl` (med `libris_via_oai.sh`) för att hämta Libris-poster till Koha ersätter det här pluginet skriptet. Skriptets YAML-alternativ blir en Koha-importprofil, en matchningsregel och en MARC-modifieringsmall (Tools → MARC modification templates), plus två inställningar i pluginet.

**Migreringsguiden gör det mesta åt dig.** Följ *Byt från ftp2koha* på pluginets konfigurationssida och klistra in eller ladda upp din YAML-fil för ftp2koha. Guiden visar vad den blir, och inget ändras förrän du trycker på en knapp: *Tillämpa de här inställningarna* anger ramverket och fälten att behålla, och *Skapa mall* skapar en ny MARC-modifieringsmall (en befintlig mall ändras aldrig) utifrån `delete_fields`, `delete_fields_on_content`, `filter_on_852b` och `add_fields`. Den talar också om hur du bygger matchningsregeln och listar allt som inte kan överföras. Den konverterar inte skapandet av exemplar (standardvärden och särskilda värden för exemplar) ännu; ställ in det för hand. Därefter väljer du den nya mallen i din importprofil. Tabellen nedan är den fullständiga översikten.

| Alternativ i ftp2koha | I det här pluginet |
|---|---|
| `libris_via_oai.sh`, `export.properties` | **Libris exportprofil** på konfigurationssidan. Pluginet håller själv reda på tidsfönstret. |
| `frameworkcode` | Inställningarna **framework** och **overlay framework**. |
| `fallback_to_001_matching`, `match_on_isbn` | **Matchningsregeln** (Administration → Record matching rules) i din importprofil. Använd 001 som matchpunkt med 003 som obligatorisk kontroll; lägg till en andra, lägre poängsatt 001-matchpunkt för reservmatchningen och en ISBN-matchpunkt (020$a) om du vill matcha på ISBN. |
| Beteende vid insättning/uppdatering | Profilens **overlay-**, **no-match-** och **exemplaråtgärder**. |
| `delete_fields` | En åtgärd *delete field* per fält i modifieringsmallen. |
| `delete_fields_on_content` | En åtgärd *delete field* med villkoret *if* fältets delfält *matches* ett reguljärt uttryck, t.ex. `^qlit$`. |
| `filter_on_852b` | En åtgärd *delete field* på 852 med villkoret *if* 852$b *does not match* `^(A\|X)$`. |
| `add_fields` | En åtgärd *add field* med villkoret *if* fältet *does not exist*. |
| `preserve_fields` | Pluginets inställning **Fält att behålla när en post uppdateras** (en lista med fältnummer, t.ex. `942, 590`). Den fungerar som i ftp2koha: de fälten hämtas från den befintliga posten och de inkommande slängs. |
| `item_values_from_record`, `callnumber_field` | En åtgärd *copy field*, t.ex. 852$h till 952$o. Upprepade värden sätts inte ihop med avgränsare. |
| `skip_items`, standardvärden och `special_items` för exemplar | Kryssa i *Parse items* i importprofilen och sätt dess exemplaråtgärd till *Add items only for new records*. Bygg exemplaret med *update field*-åtgärder på 952 (en per delfält: den första skapar fältet, de övriga lägger till i det); en senare åtgärd med villkor, t.ex. att 008 position 22 matchar `^.{22}j`, skriver över det tidigare värdet. När flera villkor stämmer vinner det sista, där ftp2koha använde det första. Detta är inte testat mot Libris-data, så kontrollera en stagad batch först. |
| `--test` | Låt **auto-commit** vara avstängt och granska den stagade batchen. |
| `cleanup`, `local_dir`, `subtract_hours`, `ftp_*` | Behövs inte: pluginet hämtar direkt från Libris API. |

Två saker fungerar annorlunda. Modifieringsmallen körs när posterna stagas, före matchningen, så den behandlar nya och matchade poster lika (ftp2koha tillämpade vissa alternativ bara på den ena eller andra gruppen); bara exemplaråtgärden kan skilja dem åt. Pluginet hanterar dessutom poster som Libris har tagit bort, vilket ftp2koha aldrig gjorde.

**Finns inte i pluginet:**

- Att hoppa över poster utifrån innehåll (`skip_records`). En modifieringsmall kan inte slänga en post.
- Att uppdatera anteckningar eller andra fält på befintliga exemplar när en post ändras (`update_item_values_from_record`).
- Att skapa streckkoder för importerade exemplar (`barcode: auto`).
- Att hämta från FTP eller någon annan källa än Libris, och att importera om ett intervall av daterade filer (`import_backlog.pl`). Filer från andra källor kan fortfarande läsas in för hand med Tools → Stage MARC records for import, med samma importprofil.

## Utveckling

```bash
export KOHA_PLUGIN_DIR=$(pwd) && prove t/
npm run release:patch   # höj version, tagga, pusha (CI bygger .kpz)
```

## Licens

Det här pluginet är licensierat under GNU Affero General Public License v3.0 eller senare (`AGPL-3.0-or-later`). Se [LICENSE](LICENSE).

<!-- Translated from README.md at v0.5.2. When README.md changes, update this file to match and bump the version in this comment. -->
