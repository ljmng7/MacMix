<p align="center">
  <img src="../images/og-image.webp" alt="MacMix — Der ganze Sound deines Mac. Alles in MacMix. Ein nativer Mixer für die macOS-Menüleiste: Systemlautstärke, Aus- und Eingabegeräte und der Ton jeder App." width="100%">
</p>

<p align="center">
  <a href="https://github.com/ljmng7/MacMix/releases/latest"><img src="https://img.shields.io/github/v/release/ljmng7/MacMix?label=release&color=7A5CFA" alt="Latest release"></a>
  <a href="https://github.com/ljmng7/MacMix/stargazers"><img src="https://img.shields.io/github/stars/ljmng7/MacMix?style=flat&color=F5B301&logo=github" alt="GitHub stars"></a>
  <a href="https://github.com/ljmng7/MacMix/releases"><img src="https://img.shields.io/github/downloads/ljmng7/MacMix/total?color=2F80ED" alt="Downloads"></a>
  <img src="https://img.shields.io/badge/macOS-14.4%2B-111111?logo=apple&logoColor=white" alt="macOS 14.4+">
  <img src="https://img.shields.io/badge/Swift-SwiftUI-F05138?logo=swift&logoColor=white" alt="Swift, SwiftUI">
  <a href="../../LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-3DA639" alt="GPL-3.0"></a>
</p>

<p align="center">
  <a href="https://x.com/jazminli57"><img src="https://img.shields.io/badge/Follow-%40jazminli57-000000?logo=x&logoColor=white" alt="Follow @jazminli57 on X"></a>
</p>

<p align="center">
  <a href="https://trendshift.io/repositories/197969?utm_source=trendshift-badge&amp;utm_medium=badge&amp;utm_campaign=badge-trendshift-197969" target="_blank" rel="noopener noreferrer"><img src="https://trendshift.io/api/badge/trendshift/repositories/197969/daily?language=Swift" alt="ljmng7%2FMacMix | Trendshift" width="250" height="55"/></a>
</p>

<p align="center">
  <a href="../../README.md">English</a> · <a href="README.zh-Hans.md">简体中文</a> · <a href="README.zh-Hant.md">繁體中文</a> · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a> · <a href="README.fr.md">Français</a> · <b>Deutsch</b> · <a href="README.es.md">Español</a> · <a href="README.it.md">Italiano</a> · <a href="README.pt-BR.md">Português (Brasil)</a> · <a href="README.ru.md">Русский</a> · <a href="README.ar.md">العربية</a> · <a href="README.hi.md">हिन्दी</a> · <a href="README.id.md">Bahasa Indonesia</a> · <a href="README.th.md">ไทย</a> · <a href="README.vi.md">Tiếng Việt</a> · <a href="README.tr.md">Türkçe</a> · <a href="README.nl.md">Nederlands</a> · <a href="README.pl.md">Polski</a>
</p>

<p align="center">
  <a href="https://github.com/ljmng7/MacMix/releases/latest/download/MacMix.dmg">
    <img src="https://img.shields.io/badge/F%C3%BCr_macOS_laden-MacMix.dmg-111111?style=for-the-badge&logo=apple&logoColor=white&labelColor=7A5CFA" alt="MacMix für macOS laden">
  </a>
</p>

<p align="center">
  <a href="#funktionen">Funktionen</a> ·
  <a href="#open-source-und-distribution">Open Source vs. Distribution</a> ·
  <a href="#installation">Installation</a> ·
  <a href="#datenschutz">Datenschutz</a> ·
  <a href="#aus-dem-quellcode-erstellen">Aus dem Quellcode erstellen</a> ·
  <a href="#macmix-unterstützen">Unterstützen</a> ·
  <a href="#lizenz-und-marke">Lizenz</a>
</p>

---

> [!CAUTION]
> Zum Erstellen aus dem Quellcode brauchst du Xcode 26 oder neuer; empfohlen wird Xcode 27. Mit Xcode 16 und älter lässt sich MacMix nicht erstellen. Siehe [Aus dem Quellcode erstellen](#aus-dem-quellcode-erstellen).

## Warum MacMix

macOS gibt dir einen einzigen Lautstärkeregler. MacMix gibt dir den Rest: Mach eine laute App leiser, ohne die Musik anzufassen, wechsle mit einem Klick zwischen AirPods, Lautsprechern und Monitor, und wähle vor einem Anruf das richtige Mikrofon. Alles in einem kompakten, nativen Fenster in der Menüleiste, ohne die Systemeinstellungen zu öffnen.

## Funktionen

### 🔊 Lautstärke

- **Systemlautstärke** des aktuellen Ausgabegeräts, direkt in der Menüleiste.
- **Lautsprecher externer Displays** über DDC/CI, wenn macOS keine Lautstärkeregelung anbietet, mit Korrekturen für Monitore, die ungewöhnliche Wertebereiche melden.
- **Echte Null**: Bei 0 % ist das Gerät wirklich stumm, ohne leisen Restpegel.

### 🎧 Geräte

- **Ausgabe wechseln** zwischen Lautsprechern, Kopfhörern, AirPods, Displays und mehr.
- **AirPlay-Empfänger mit Namen**: Jeder HomePod und jeder AirPlay-Lautsprecher hat eine eigene Zeile, und du kannst aus einer aktiven Gruppe zu einem einzelnen Empfänger wechseln.
- **Erkennbare Symbole** für AirPods, Beats, HomePod, Apple TV, externe Displays und die eingebauten Lautsprecher deines Mac, dazu das Symbol, das ein Gerät selbst mitbringt.
- **Mikrofon wechseln** und die Eingangslautstärke im selben Fenster anpassen.
- **Pro-Steuerung**: Bluetooth-Akkustände prüfen sowie Geräuschkontrolle und 3D-Audio direkt umschalten.
- **Anheften & Ausblenden**: Bevorzugte Ein- und Ausgabegeräte im Panel anheften oder nicht benötigte ausblenden.

### 🎚️ Lautstärke pro App

- **Mach jede App leiser**, während sie spielt, oder verstärke sie auf bis zu **200 %** (optional in den Einstellungen).
- **Merkt sich deine Pegel** und stellt sie wieder her, wenn die App erneut spielt.
- **Findet die echte App** hinter Web-Wiedergabe, auch bei iPad-Apps, die Medien über WebKit abspielen.
- **Anheften, Ausblenden & Sperrliste**: Mix-Apps im Panel anheften oder ausblenden; ausgeblendete Apps bleiben mit der Sperrliste synchron und werden vom Mischen ausgenommen.

### 🍃 Leicht gebaut

- Läuft unauffällig in der Menüleiste, mit optionalem Fenster für Einstellungen.
- Natives SwiftUI, Audio wird lokal in Echtzeit verarbeitet, kein Konto nötig.
- Die offizielle App aktualisiert sich selbst über Sparkle.

## Open Source und Distribution

**Alle Funktionen von MacMix sind Open Source – MacMix Studio eingeschlossen.** Wenn du dieses Repository selbst baust, bekommst du die vollständige App mit allen freigeschalteten Funktionen: ohne Lizenz, ohne Konto, ohne Einschränkungen.

Der Download auf der Releases-Seite ist **Distribution**: der offizielle Build derselben App. Er ist kostenlos nutzbar, und **MacMix Studio** ist ein optionaler Einmalkauf (mit 14-tägiger kostenloser Testversion), der die Studio-Funktionen in diesem Build freischaltet. Es gibt keine separate „Studio-App“ – eine Lizenz schaltet Funktionen in derselben App frei, und deine Einstellungen bleiben erhalten.

| Enthaltene Funktionen | <div align="center">Aus dem Quellcode<br><sub>(dieses Repository)</sub><br><sub>&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;</sub></div> | <div align="center">Distribution<br><sub>(kostenlos)</sub><br><sub>&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;</sub></div> | <div align="center">Distribution<br><sub>(Studio)</sub><br><sub>&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;</sub></div> |
| --- | :---: | :---: | :---: |
| System-, Display- und App-Lautstärke | ✅ | ✅ | ✅ |
| Wechsel von Ausgabe-, AirPlay- und Eingabegeräten | ✅ | ✅ | ✅ |
| 200 % Verstärkung pro App | ✅ | ✅ | ✅ |
| Feedback mit anonymisierten Diagnoseprotokollen | ✅ | ✅ | ✅ |
| **Pro-Steuerung** — Akkustand von Bluetooth-Geräten, Hörmodus und 3D-Audio | ✅ | ✅ | ✅ |
| **Sperrliste** — bestimmte Apps vom Mischen ausnehmen | ✅ | ✅ | ✅ |
| **Anheften & Ausblenden** — Geräte und Apps im Panel anheften oder ausblenden | ✅ | ✅ | ✅ |
| **Eigener EQ** — Klang jeder App anpassen und als Voreinstellung sichern | ✅ | — | ✅ |
| **Ausgabe auf mehrere Geräte** — eine App auf mehreren Geräten gleichzeitig, jedes mit eigener Lautstärke | ✅ | — | ✅ |
| **Audiofokus** — andere Apps automatisch leiser stellen, wenn das Mikrofon genutzt wird oder ausgewählte Apps Ton wiedergeben | ✅ | — | ✅ |
| **Aktuelle Wiedergabe** — laufende Medien in der Menüleiste und auf dem Sperrbildschirm sehen und steuern | ✅ | — | ✅ |
| **Szenenvoreinstellungen** — Geräte und App-Lautstärken sichern und mit einem Klick wechseln | ✅ | — | ✅ |
| **Systemlautstärkeregelung** — Lautstärketasten für eine feinere Regelung übernehmen, plus Mix- und Szenen-Kurzbefehle | ✅ | — | ✅ |
| **Eingabegerät sperren** — verhindern, dass macOS das Mikrofon wechselt | ✅ | — | ✅ |
| **Personalisierung** — eigene Designfarben, Menüleistensymbol-Stile und dynamisches Wechseln | ✅ | — | ✅ |
| Vom Entwickler signiert und notarisiert | — | ✅ | ✅ |
| Automatische Updates | — | ✅ | ✅ |
| **Frühzugang zu Betaversionen** — neue Funktionen zuerst ausprobieren | — | ✅ | ✅ |

> [!NOTE]
> Privat bleiben nur die Teile, die ausschließlich für Distribution existieren: Lizenzaktivierung, Kaufablauf, Einführung und Updater. Keiner davon wird zum Bauen oder Ausführen von MacMix benötigt, und Builds aus diesem Repository enthalten keinen davon.

## Installation

1. Lade [`MacMix.dmg`](https://github.com/ljmng7/MacMix/releases/latest/download/MacMix.dmg) aus der neuesten Version herunter.
2. Öffne das Image und ziehe **MacMix** in den Ordner **Programme**.
3. Starte MacMix und klicke auf sein Symbol in der Menüleiste.

**Voraussetzungen:** macOS Sonoma 14.4 oder neuer. Für die Lautstärke pro App wird beim ersten Mal die Berechtigung **Systemaudioaufnahme** abgefragt; alles andere funktioniert ohne sie.

## Datenschutz

MacMix verarbeitet Audio **lokal auf deinem Mac**. Audio wird nie aufgenommen, gespeichert oder hochgeladen.

Die Lautstärke pro App basiert auf Audio-Prozess-Taps von macOS. Deshalb fragt macOS nach der Berechtigung Systemaudioaufnahme, bevor MacMix die Lautstärke einer anderen App ändern kann. MacMix nutzt diese Berechtigung nur für das lokale Mischen in Echtzeit.

## Aus dem Quellcode erstellen

Zum Erstellen aus dem Quellcode brauchst du Xcode 26 oder neuer; empfohlen wird Xcode 27. Mit Xcode 16 und älter lässt sich MacMix nicht erstellen.

```sh
git clone https://github.com/ljmng7/MacMix.git
cd MacMix
open MacMix.xcodeproj
```

Wähle das Schema **MacMix** und klicke auf **Run**. Xcode lädt die Swift-Pakete (MenuBarExtraAccess und Swift Atomics) automatisch. In deinem Build sind alle Studio-Funktionen freigeschaltet.

Ohne Entwicklerteam signiert Xcode die App nur zur lokalen Ausführung, und macOS fragt nach jedem neuen Build eventuell erneut nach der Berechtigung **Systemaudioaufnahme**. Damit die Berechtigung erhalten bleibt, kopiere `Config/Local.example.xcconfig` nach `Config/Local.xcconfig` und trage dein eigenes `DEVELOPMENT_TEAM` ein. Die Datei wird von Git ignoriert.

Aus dem Quellcode gebaute Versionen aktualisieren sich nicht selbst. Für ein Update lädst du den neuesten Quellcode und baust erneut.

Die Regressionstests sind einfache Skripte, die nur die Xcode-Befehlszeilentools benötigen:

```sh
for test in tests/run-*.sh; do bash "$test"; done
```

<details>
<summary><strong>Hinweise und Einschränkungen</strong></summary>

<br>

- Apps erscheinen im Mixer nur, solange macOS meldet, dass sie Audio ausgeben.
- Die Pegel pro App werden lokal gespeichert und wiederhergestellt, wenn dieselbe App erneut spielt.
- Die Display-Lautstärke erfordert einen Monitor, der DDC/CI-Lautsprecherlautstärke (VCP `0x62`) über das aktuelle Kabel oder Dock unterstützt. DisplayLink-Adapter, manche HDMI-Verbindungen, Fernseher und Displays mit im OSD-Menü deaktiviertem DDC/CI bieten das möglicherweise nicht an.
- Die Namen von AirPlay-Empfängern stammen aus den Datenquellen des AirPlay-Geräts. Meldet macOS keinen Namen, zeigt MacMix das allgemeine AirPlay-Gerät, statt zu raten.

</details>

## MacMix unterstützen

Das Bauen aus dem Quellcode ist und bleibt kostenlos. Wenn MacMix zu deinem Alltag gehört, überlege, **MacMix Studio** zu kaufen: ein Einmalkauf, der die Studio-Funktionen in Distribution freischaltet – der signierten, notarisierten App, die sich selbst aktuell hält – und die Entwicklung von MacMix direkt finanziert.

<p align="center">
  <a href="https://macmix.jazminli.com/studio"><img src="https://img.shields.io/badge/Holen-MacMix_Studio-7A5CFA?style=for-the-badge&labelColor=241A3D" alt="MacMix Studio holen"></a>
</p>

Fehlerberichte und Ideen sind in den [Issues](https://github.com/ljmng7/MacMix/issues) willkommen. Wenn du Code beitragen möchtest, lies den [Leitfaden für Beiträge](../../CONTRIBUTING.md); Pull Requests erfordern eine unterzeichnete Contributor License Agreement (CLA).

## Lizenz und Marke

MacMix ist freie Software: Du kannst sie unter den Bedingungen der [GNU General Public License, Version 3](../../LICENSE) (GPL-3.0) weitergeben und/oder verändern. Versionen bis einschließlich 2.3.2 wurden unter der MIT-Lizenz veröffentlicht; Code, den du unter diesen Bedingungen erhalten hast, bleibt unter ihnen verfügbar.

**Marke.** Der Name „MacMix“ und das MacMix-App-Symbol kennzeichnen die offizielle App und sind offiziellen Builds vorbehalten. Die GPL gilt für den Code, nicht für Name oder Marke. Wenn du einen Fork oder einen veränderten Build verbreitest, gib ihm einen anderen Namen, ein anderes Symbol und eine andere Bundle-ID, und gib ihn nicht als das offizielle MacMix aus. MacMix für dich selbst zu bauen und zu nutzen ist immer in Ordnung.

App-Symbol, Screenshots und andere Markenelemente fallen **nicht** unter die GPL und dürfen nicht ohne Erlaubnis weiterverwendet werden – siehe [Markenelemente](../../BRAND-ASSETS.md).
