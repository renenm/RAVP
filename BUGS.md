# Fehlerprüfung in RAVP

Geprüft am 4. Dezember 2026 mit RAVP 0.2.1, Commit `290d3d1`, auf macOS 27.0.1 (Apple Silicon). Typprüfung, Frontend-Build und beide Testläufe (`npm test` und `npm test -- --bundled`) waren erfolgreich.

Die Servertests liefen mit dem nativen Swift-Dienstmanager, den mitgelieferten Komponenten, Wegwerfdatenbanken und einer temporären Hosts-Datei. Die UI-Befunde wurden am gebauten React-Frontend in Chrome 158 mit simulierten Antworten der macOS-Bridge reproduziert. Die angegebenen Fenstermaße beziehen sich auf diesen Browsertest.

## Nachprüfung der Korrekturen

Die Nachprüfung hat alle zehn Befunde bestätigt. `npm run build`, `npm run app`, `npm test` und `npm test -- --bundled` waren erfolgreich. Die nativen Regressionstests verwenden die gebündelte MariaDB 11.8.10, Caddy 2.11.9 und eine temporäre Hosts-Datei. Die UI-Korrekturen wurden mit dem Frontend aus dem gebauten App-Bundle in Chrome 158 bei 720 × 570 mit simulierter macOS-Bridge geprüft. Die optionalen Homebrew-Integrationen wurden lokal mangels installierter Testkomponenten ausgelassen.

## BUG-01 · Hoch · Nach Änderung des Datenbankbenutzers sind bestehende SQL-Views unlesbar

- **Reproduktion.** In einer Testinstanz als Standardbenutzer `root` die folgenden Anweisungen in der Datenbank `app` ausführen.

  ```sql
  CREATE TABLE inventory (qty INT);
  INSERT INTO inventory VALUES (7);
  CREATE VIEW totals AS SELECT SUM(qty) FROM inventory;
  SELECT * FROM totals;
  ```

  Unter **Edit Credentials…** ausschließlich den Benutzernamen auf `demo` ändern. Mit diesem Benutzer erneut `SELECT * FROM totals` ausführen.
- **Beobachtet.** Vorher liefert die View `7`. Nach erfolgreichem Speichern meldet MariaDB 11.8.10 beim Lesen der View `ERROR 1045 (28000)`. Derselbe Benutzer kann die zugrunde liegende Tabelle lesen. `SHOW CREATE VIEW totals` weist weiterhin den inzwischen entfernten Benutzer `root@localhost` als `DEFINER` aus.
- **Erwartet.** Vorhandene Views bleiben nach einer erfolgreichen Änderung benutzbar. Kann RAVP die Abhängigkeit nicht erhalten, muss die Änderung vor dem Entfernen des alten Kontos mit einem Hinweis abbrechen. [Benutzerwechsel in Database.swift](native/Database.swift#L116)
- **Behoben.** RAVP prüft vor der Umstellung, ob der bisherige Benutzer als `DEFINER` einer View, Routine, eines Triggers oder Events eingetragen ist. Im Konfliktfall benennt die Meldung das betreffende SQL-Objekt. Im Test ließ sich die View anschließend mit dem bisherigen Login lesen. Sobald die Abhängigkeit entfernt war, gelang der Benutzerwechsel. Ich halte den Abbruch hier für sinnvoll, weil eine automatische Neuzuordnung die Ausführungsrechte gespeicherter SQL-Objekte ändern kann. [Prüfung in Database.swift](native/Database.swift#L190) · [MariaDB-Dokumentation zu Views](https://mariadb.com/docs/server/server-usage/views/create-view) · [MySQL-Dokumentation zu gespeicherten SQL-Objekten](https://dev.mysql.com/doc/refman/8.4/en/stored-objects-security.html)

## BUG-02 · Hoch · Ein Hostkonflikt blockiert andere Instanzen

- **Reproduktion.** In einer Testumgebung mit einer bestehenden manuellen Zuordnung `192.0.2.1 taken.test` eine Instanz für `taken.test` anlegen. Nach dem erwarteten Startfehler eine zweite Instanz für das freie `free.test` mit einem anderen freien HTTPS-Port anlegen und starten.
- **Beobachtet.** Auch die zweite Instanz meldet den Konflikt mit `taken.test`. Nach Archivieren der ersten startet die zweite mit denselben Einstellungen. Sind zwei Instanzen von je einem manuellen Konflikt betroffen, scheitert sogar das Archivieren jeder einzelnen am Hostnamen der jeweils anderen. Im Test wurde auch die Umbenennung auf einen freien Hostnamen zurückgerollt.
- **Erwartet.** Ein Konflikt betrifft die zugehörige Instanz. Andere Instanzen lassen sich starten, und die betroffenen Einträge lassen sich einzeln über die Oberfläche korrigieren oder archivieren. [Hostname-Abgleich beim Start](native/Engine.swift#L233) · [Archivieren](native/Engine.swift#L178)
- **Behoben.** Beim Starten, Ändern und Wiederherstellen ist der benötigte Hostname der jeweiligen Instanz maßgeblich. Den Konflikt eines anderen Hostnamens überspringt der Abgleich. Archivieren entfernt die RAVP-Zuordnung auch bei einem Konflikt in einer zweiten Instanz. Manuelle Einträge haben Vorrang. [Hosts-Abgleich in Hosts.swift](native/Hosts.swift#L64)

## BUG-03 · Mittel · Caddy liefert für Verzeichnisse mit index.html einen 404

- **Reproduktion.** Einen Ordner mit `index.html`, `docs/index.html` und einer ausführbaren `check.php` bereitstellen. In **Advanced** den Webserver **Caddy** wählen, PHP aktiviert lassen und die Instanz starten. Die Startseite und `/docs/` aufrufen.
- **Beobachtet.** Beide Verzeichnisadressen liefern HTTP 404 und `File not found.`. Der direkte Abruf von `/index.html`, `/docs/index.html` und `/check.php` liefert jeweils HTTP 200. Mit dem mitgelieferten Apache liefern auch beide Verzeichnisadressen für denselben Ordner HTTP 200.
- **Erwartet.** **Open in Browser** zeigt die vorhandene HTML-Startseite. Dasselbe gilt für die Indexdatei eines Unterordners. [Caddy-Konfiguration in Web.swift](native/Web.swift#L14)
- **Behoben.** Caddy sucht bei PHP-Betrieb nach `index.php` und `index.html` im angefragten Verzeichnis, bevor es auf `index.php` im Website-Ordner zurückfällt. Verzeichnisaufrufe ohne abschließenden Schrägstrich werden mit ihren Query-Parametern auf die kanonische Adresse umgeleitet. [Caddy-Dokumentation zu `php_fastcgi`](https://caddyserver.com/docs/caddyfile/directives/php_fastcgi)

## BUG-04 · Mittel · Umbenennen einer älteren Instanz schaltet die Hosts-Verwaltung ein

- **Reproduktion.** Eine aus 0.1.1 übernommene Instanz mit `.test`-Adresse verwenden, bei der **Manage this hostname in macOS** deaktiviert war. In 0.2.1 unter **Instance Settings…** ausschließlich **Name** ändern und speichern.
- **Beobachtet.** Bereits der Speichervorgang der Oberfläche übergibt `manageHosts: true`, obwohl zuvor `false` gespeichert war. Der native Dienst stößt damit bei einer gestoppten, unarchivierten Instanz den Hosts-Abgleich an. Ein reiner Namenswechsel kann dadurch eine macOS-Freigabe anfordern oder an einer manuellen Zuordnung scheitern.
- **Erwartet.** Das Umbenennen erhält die vorhandene Einstellung für die Hostnamenverwaltung. [Öffnen des Editors in main.tsx](src/main.tsx#L121) · [Verarbeitung in Engine.swift](native/Engine.swift#L152)
- **Behoben.** Der Editor übernimmt den gespeicherten Wert für `manageHosts`. Bei einem alten Datensatz ohne `options` lädt er den bisherigen Standard `false`. Beide Fälle wurden beim Umbenennen geprüft.

## BUG-05 · Mittel · Eine Caddy-Instanz meldet nach Verschieben des Website-Ordners weiterhin „Running“

- **Reproduktion.** Eine Caddy-Instanz starten und eine vorhandene `/index.html` abrufen. Die Instanz stoppen, den Website-Ordner im Finder umbenennen und die Instanz erneut starten.
- **Beobachtet.** Der Start gelingt laut Dienstmanager, der Snapshot meldet `running = true`. Dieselbe Datei liefert jetzt HTTP 404. Beim Start erscheint kein Hinweis auf den fehlenden Ordner.
- **Erwartet.** Beim Start weist RAVP auf den fehlenden Ordner hin und ermöglicht dessen Neuauswahl, bevor es die Instanz als einsatzbereit anzeigt. [Startablauf in Engine.swift](native/Engine.swift#L215)
- **Behoben.** Der Start prüft den hinterlegten Pfad, bevor die Komponenten laufen. Die Meldung nennt den fehlenden Pfad und verweist bei bestehenden Websites auf **Instance Settings → Change Folder…**. Bei einer von RAVP eingerichteten WordPress-Instanz nennt sie den Pfad, an dem die Installation wiederhergestellt werden kann.

## BUG-06 · Mittel · Eine statische Bestandsinstanz kann nach Aktivierung von PHP nicht zu „Static files only“ zurückkehren

- **Reproduktion.** Bei einer übernommenen Instanz mit deaktiviertem PHP **Instance Settings… → Advanced → PHP Version** öffnen. Eine PHP-Version auswählen und anschließend im selben Dialog die ursprüngliche Einstellung suchen.
- **Beobachtet.** Mit der Auswahl verschwindet **Static files only** aus der Liste. Vor dem Speichern verwirft **Cancel** auch alle anderen Änderungen. Nach dem Speichern bietet die Oberfläche keine Möglichkeit mehr, den statischen Betrieb wiederherzustellen.
- **Erwartet.** Bei einer statischen Instanz lässt sich PHP im selben Auswahlfeld wieder deaktivieren. [PHP-Auswahl in instance-form.tsx](src/instance-form.tsx#L18)
- **Behoben.** **Static files only** bleibt für bestehende Instanzen ohne WordPress auswählbar, auch nach dem Speichern und erneuten Öffnen des Editors. RAVP merkt sich beim Abschalten das zuletzt gewählte PHP-Paket. WordPress setzt PHP voraus.

## BUG-07 · Mittel · „Change Folder…“ überschreibt manuell eingegebenen Namen und Hostnamen

- **Reproduktion.** **New Server Instance** öffnen und einen Ordner wählen. **Name** auf `Shop` und **Local Hostname** auf `backend.test` setzen. Über **Change Folder…** den Unterordner `public` wählen.
- **Beobachtet.** RAVP ersetzt die beiden Eingaben durch `public` und `public.test`. Wer anschließend **Add & Start** wählt, erstellt die Instanz mit der anderen Adresse.
- **Erwartet.** Automatische Vorschläge dürfen dem Ordnernamen folgen. Bereits manuell festgelegte Werte bleiben beim Wechsel des Website-Ordners erhalten. [Ordnerwechsel in main.tsx](src/main.tsx#L140)
- **Behoben.** Der Editor merkt sich für beide Felder, ob sie manuell bearbeitet wurden. Solange der Hostname automatisch erzeugt wird, folgt er dem Instanznamen. Ein neu gewählter Ordner liefert den Namensvorschlag für ein bisher automatisch ausgefülltes Namensfeld.

## BUG-08 · Mittel · Lange Instanznamen schieben „Restore“ aus dem sichtbaren Archiv

- **Reproduktion.** Einer Instanz einen zulässigen Namen aus 80 zusammenhängenden Großbuchstaben geben (getestet mit `M`). Die Instanz archivieren und **Archive** bei der unterstützten Mindestfenstergröße von 720 × 570 öffnen.
- **Beobachtet.** Der Hauptbereich hat 526 px sichtbare Breite, sein Inhalt belegt 1.245 px. **Restore** beginnt bei x = 1.361 px und ist erst durch horizontales Scrollen erreichbar.
- **Erwartet.** Der Name bricht um oder wird in seiner Spalte gekürzt. **Settings…** und **Restore** bleiben bei der unterstützten Fensterbreite sichtbar. [Archivzeile in style.scss](src/style.scss#L217) · [Mindestfenstergröße in App.swift](native/App.swift#L211)
- **Behoben.** Die Textspalte bricht lange Namen und Adressen um. Beide Schaltflächen waren mit einem Namen aus 80 Großbuchstaben bei 720 × 570 vollständig sichtbar.

## BUG-09 · Niedrig · Ein Startfehler erscheint als Fehler im Datenbankdialog

- **Reproduktion.** Eine Instanz mit belegtem HTTPS-Port starten. Sobald RAVP den Portkonflikt meldet, **Edit Credentials…** öffnen.
- **Beobachtet.** Der neue Dialog zeigt sofort die Meldung über den belegten HTTPS-Port an, noch bevor eine Eingabe oder ein Speicherversuch erfolgt ist.
- **Erwartet.** Der Datenbankdialog zeigt Fehler aus dem Bearbeiten der Zugangsdaten. Die Meldung zum Startversuch gehört zur Instanzansicht. [Datenbankdialog in main.tsx](src/main.tsx#L370)
- **Behoben.** Der Datenbankdialog verwaltet seine Speicherfehler selbst und leert die Meldung beim Öffnen. Der Browsertest prüft Startfehler, abgelehntes Speichern und erneutes Öffnen des Dialogs.

## BUG-10 · Niedrig · Das Aktionsmenü bleibt bei Escape und bei Klick außerhalb offen

- **Reproduktion.** In der Detailansicht **Instance Actions** (•••) öffnen. Escape drücken und anschließend auf die Überschrift **Local Address** klicken.
- **Beobachtet.** Das Menü bleibt nach beiden Aktionen über der Detailansicht stehen. Ein erneuter Klick auf ••• schließt es.
- **Erwartet.** Escape und ein Klick außerhalb schließen das Menü, ohne eine Instanzaktion auszulösen. [Aktionsmenü in main.tsx](src/main.tsx#L324)
- **Behoben.** Beide Eingaben schließen das Menü. Bei Escape kehrt der Fokus zum Menüknopf zurück, falls er vorher im Menü lag.
