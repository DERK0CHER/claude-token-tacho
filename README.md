# Claude Token Tacho

Ein Tacho als Bildschirm-Overlay für Windows, das den aktuellen Tokenverbrauch beim Vibe Coding anzeigt: für **Claude Code** und für **Codex** (den Coding-Agenten von ChatGPT).

Der Zeiger zeigt die Tokens pro Minute der letzten 60 Sekunden (Input, Output und Cache-Schreiben) auf einer Skala ×10⁶ (bis 10 Millionen). Per Rechtsklick lässt sie sich auf ×10³ umstellen. Darunter stehen die Tagessumme und der Output-Anteil.

- **Kilometerzähler:** die insgesamt verbrauchten Tokens. Der Stand wird in `tacho.state.json` gespeichert und bleibt erhalten, auch wenn Claude Code alte Protokolle löscht.
- **Rekord:** der höchste bisher erreichte Wert in Tokens pro Minute, als Text und als orange Marke am Skalenrand. Gemessen wird nur, während das Tacho läuft.

## Installation

Voraussetzung: Windows und PowerShell 7 (`pwsh`). Ein Befehl lädt das Tacho herunter, legt einen Startmenü-Eintrag an und startet es:

```powershell
irm https://raw.githubusercontent.com/DERK0CHER/claude-token-tacho/main/install.ps1 | iex
```

Installiert wird nach `%LOCALAPPDATA%\ClaudeTokenTacho`. Später startest du es über den Startmenü-Eintrag „Claude Token Tacho“.

Ohne Installation geht es auch: Repo klonen und `Tacho starten.cmd` doppelklicken.

## Bedienung

- Ziehen mit der linken Maustaste verschiebt das Tacho.
- Das Mausrad ändert die Größe.
- Rechtsklick öffnet ein Menü mit Quelle (alle, Claude Code, Codex), Skala, Deckkraft und „Beenden“.

Quelle, Skala, Position, Größe und Deckkraft werden beim Beenden in `tacho.config.json` gespeichert.

## Datenquellen

Das Tacho liest die lokalen Sitzungsprotokolle der Coding-Agenten. Es sendet nichts ins Netz und zählt alle Sitzungen auf diesem Rechner zusammen.

| App | Protokolle |
| --- | --- |
| Claude Code | `~/.claude/projects/**/*.jsonl` (oder `CLAUDE_CONFIG_DIR`) |
| Codex (CLI, IDE-Erweiterung) | `~/.codex/sessions/**/rollout-*.jsonl` (oder `CODEX_HOME`) |

Gezählt werden Input, Output und Cache-Schreiben; gecachte Input-Tokens laufen getrennt als Cache-Lesen. Das Codex-Format ist nicht offiziell dokumentiert und kann sich mit neuen Versionen ändern.

**Normaler ChatGPT-Chat** (Web oder Desktop-App) legt keine Token-Zahlen lokal ab und lässt sich deshalb nicht messen.

Das Zifferblatt (`face.png`) wurde mit Midjourney erzeugt.
