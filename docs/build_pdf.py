#!/usr/bin/env python3
"""
Génère docs/NOTES-EXPLICATION.pdf à partir de docs/NOTES-EXPLICATION.md.

Chaîne : Markdown -> HTML (Python-Markdown) -> PDF (Chrome headless) -> pagination (PyMuPDF).

Le sommaire affiche les vrais numéros de page : le document est construit deux fois,
la première passe sert à mesurer où chaque section atterrit, la seconde à écrire les
numéros. Les numéros sont réservés dès la première passe (largeur fixe), donc la
pagination ne bouge pas entre les deux.

Usage :  python docs/build_pdf.py
Prérequis : python -m pip install markdown pymupdf  +  Google Chrome installé.
"""

from __future__ import annotations

import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

import markdown

HERE = Path(__file__).resolve().parent
SRC = HERE / "NOTES-EXPLICATION.md"
OUT = HERE / "NOTES-EXPLICATION.pdf"

CHROME_CANDIDATES = [
    r"C:\Program Files\Google\Chrome\Application\chrome.exe",
    r"C:\Program Files (x86)\Google\Chrome\Application\chrome.exe",
    r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
    r"C:\Program Files\Microsoft\Edge\Application\msedge.exe",
]

WORKDIR = Path(tempfile.gettempdir()) / "opencode" / "notes-pdf"

CSS = """
@page { size: A4; margin: 16mm 15mm 20mm 15mm; }

* { -webkit-print-color-adjust: exact; print-color-adjust: exact; }

html { font-size: 10.4pt; }
body {
  font-family: "Segoe UI", "Calibri", system-ui, sans-serif;
  line-height: 1.55;
  color: #1f2328;
  margin: 0;
  hyphens: auto;
}

h1, h2, h3, h4, h5 {
  font-family: "Segoe UI Semibold", "Segoe UI", sans-serif;
  color: #0b3d5c;
  line-height: 1.25;
  break-after: avoid;
}

h2 {
  font-size: 16.5pt;
  margin: 0 0 10pt;
  padding-bottom: 6pt;
  border-bottom: 1.6pt solid #0b3d5c;
  break-before: page;
}
h3 { font-size: 12.6pt; margin: 15pt 0 5pt; }
h4 { font-size: 11.2pt; margin: 12pt 0 4pt; color: #14507a; }
h5 { font-size: 10.4pt; margin: 10pt 0 3pt; color: #14507a; }

p { margin: 5pt 0; orphans: 3; widows: 3; }
a { color: #0b62a4; text-decoration: none; }

table {
  border-collapse: collapse;
  width: 100%;
  margin: 7pt 0 12pt;
  font-size: 8.9pt;
  line-height: 1.35;
}
thead { display: table-header-group; }
tr { break-inside: avoid; }
th, td {
  border: 0.55pt solid #c6d2dc;
  padding: 3.2pt 4.6pt;
  vertical-align: top;
  text-align: left;
  overflow-wrap: anywhere;
}
th { background: #e8f0f6; font-weight: 600; color: #0b3d5c; }
tbody tr:nth-child(even) td { background: #fbfcfd; }

code {
  font-family: "Cascadia Mono", "Consolas", monospace;
  font-size: 8.5pt;
  background: #eef1f4;
  padding: 0.2pt 1.5pt;
  border-radius: 1.5pt;
  overflow-wrap: anywhere;
}

pre {
  background: #f6f8fa;
  border: 0.55pt solid #d8dee4;
  border-left: 3pt solid #0b3d5c;
  border-radius: 3pt;
  padding: 6.5pt 8pt;
  margin: 7pt 0 11pt;
  white-space: pre-wrap;
  overflow-wrap: anywhere;
  font-size: 8.5pt;
  line-height: 1.4;
  break-inside: avoid;
}
pre code { background: none; padding: 0; font-size: 8.5pt; }

blockquote {
  margin: 7pt 0 10pt;
  padding: 5pt 9pt;
  border-left: 3pt solid #2f7fb3;
  background: #f2f7fb;
  color: #1b3d55;
  break-inside: avoid;
}
blockquote p { margin: 2.5pt 0; }
blockquote > *:first-child { margin-top: 0; }
blockquote > *:last-child { margin-bottom: 0; }
blockquote blockquote { background: #e9f1f8; }

ul, ol { margin: 5pt 0; padding-left: 17pt; }
li { margin: 2pt 0; }
li > p { margin: 2pt 0; }

hr { border: none; border-top: 0.55pt solid #d8dee4; margin: 10pt 0; }

/* ---------- sommaire ---------- */
.toc { break-before: page; }
.toc::before {
  content: "Sommaire";
  display: block;
  font-family: "Segoe UI Semibold", "Segoe UI", sans-serif;
  font-size: 16.5pt;
  color: #0b3d5c;
  border-bottom: 1.6pt solid #0b3d5c;
  padding-bottom: 6pt;
  margin-bottom: 12pt;
}
.toc ul { list-style: none; padding-left: 0; margin: 4pt 0; }
.toc > ul { column-count: 2; column-gap: 12mm; }
.toc li { margin: 1.4pt 0; font-size: 8.9pt; break-inside: avoid; }
.toc ul ul { padding-left: 9pt; font-size: 8.2pt; }
.toc a { color: #17465f; display: flex; align-items: baseline; gap: 3pt; }
.toc a .t { flex: 1 1 auto; }
.toc a .pnum {
  flex: 0 0 auto;
  min-width: 2.4em;
  text-align: right;
  font-size: 8.2pt;
  color: #7b8b99;
  font-variant-numeric: tabular-nums;
}

/* ---------- page de garde ---------- */
.cover {
  height: 245mm;
  display: flex;
  flex-direction: column;
  justify-content: space-between;
  break-after: page;
  padding-top: 6mm;
}
.cover .band {
  height: 6mm;
  background: linear-gradient(90deg, #0b3d5c 0%, #2f7fb3 60%, #7fb6d6 100%);
  border-radius: 1mm;
  margin-bottom: 14mm;
}
.cover .kicker {
  font-size: 10pt;
  letter-spacing: 2.2pt;
  text-transform: uppercase;
  color: #2f7fb3;
  font-weight: 600;
  margin: 0 0 6mm;
}
.cover h1 { font-size: 34pt; line-height: 1.12; margin: 0 0 6mm; color: #0b3d5c; }
.cover .subtitle { font-size: 13pt; color: #3d5c70; margin: 0 0 16mm; line-height: 1.5; }
.cover .meta { border-top: 0.7pt solid #c6d2dc; padding-top: 5mm; font-size: 9.6pt; color: #3d5c70; }
.cover .meta div { margin: 2mm 0; }
.cover .meta b { color: #0b3d5c; }
.cover .note {
  background: #f2f7fb;
  border-left: 3pt solid #2f7fb3;
  padding: 4mm 5mm;
  font-size: 9.6pt;
  color: #1b3d55;
  margin-top: 10mm;
}
.cover .foot {
  font-size: 8.4pt;
  color: #7b8b99;
  border-top: 0.7pt solid #e2e8ed;
  padding-top: 3mm;
}
"""

COVER = """
<section class="cover">
  <div>
    <div class="band"></div>
    <p class="kicker">Projet 2 &middot; Infrastructure Cloud</p>
    <h1>Web Application<br>Haute Disponibilit&eacute;</h1>
    <p class="subtitle">
      Documentation compl&egrave;te de compr&eacute;hension<br>
      AWS &middot; Terraform &middot; Multi-AZ &middot; us-east-1
    </p>
  </div>
  <div>
    <div class="note">
      <b>Comment lire ce document.</b> Chaque fichier Terraform est expliqu&eacute; dans le
      m&ecirc;me ordre : r&ocirc;le, analogie, code bloc par bloc, liens avec les autres
      fichiers, limites assum&eacute;es, questions pi&egrave;ges du jury et phrases pr&ecirc;tes
      &agrave; dire. Les annexes A &agrave; H couvrent les fichiers un par un ;
      les sections 1 &agrave; 11 posent le vocabulaire et les d&eacute;cisions d'architecture.
    </div>
    <div class="meta">
      <div><b>Source</b> &mdash; <code>docs/NOTES-EXPLICATION.md</code></div>
      <div><b>P&eacute;rim&egrave;tre</b> &mdash; 15 fichiers Terraform, du r&eacute;seau au <code>user_data</code></div>
      <div><b>D&eacute;p&ocirc;t</b> &mdash; github.com/Mehdiamellah/cloud-native-app</div>
      <div><b>&Eacute;tat</b> &mdash; 70 ressources valid&eacute;es au <code>plan</code>, 0 d&eacute;ploy&eacute;e</div>
      <div><b>Date</b> &mdash; 7 d&eacute;cembre 2026</div>
    </div>
  </div>
  <div class="foot">
    Document de travail &mdash; aucune ressource n'a &eacute;t&eacute; d&eacute;ploy&eacute;e :
    seuls <code>terraform validate</code> et <code>terraform plan</code> ont &eacute;t&eacute; ex&eacute;cut&eacute;s.
  </div>
</section>
"""


def find_chrome() -> str:
    for candidate in CHROME_CANDIDATES:
        if Path(candidate).exists():
            return candidate
    found = shutil.which("chrome") or shutil.which("msedge")
    if found:
        return found
    sys.exit("Chrome/Edge introuvable : impossible de produire le PDF.")


def build_html(source: str, page_map: dict[str, int]) -> tuple[str, list]:
    """Construit le HTML. `page_map` = ancre -> numéro de page (vide à la 1re passe)."""
    text = source.replace("\r\n", "\n")

    m = re.match(r"# (.+)\n", text)
    title = m.group(1).strip() if m else "Notes de compréhension"
    if m:
        text = text[m.end():].lstrip("\n")

    # le sommaire manuel (ancres GitHub) est remplacé par un vrai TOC
    try:
        start = text.index("## Sommaire")
        end = text.index("\n---\n", start)
        text = text[:start] + "[TOC]\n" + text[end:]
    except ValueError:
        pass

    md = markdown.Markdown(
        extensions=["extra", "toc", "sane_lists"],
        extension_configs={"toc": {"toc_depth": "2-3", "permalink": False}},
        output_format="html5",
    )
    body = md.convert(text)

    # numéros de page dans le sommaire (largeur réservée même quand le numéro est inconnu)
    toc_match = re.search(r'<div class="toc">.*?</div>', body, re.S)
    if toc_match:
        toc_html = toc_match.group(0)

        def add_number(match: re.Match) -> str:
            anchor = match.group(1)
            page_no = page_map.get(anchor)
            label = str(page_no) if page_no else "&nbsp;"
            inner = match.group(2)
            return (
                f'<a href="#{anchor}">'
                f'<span class="t">{inner}</span>'
                f'<span class="pnum">{label}</span></a>'
            )

        toc_numbered = re.sub(
            r'<a href="#([^"]+)">(.*?)</a>', add_number, toc_html, flags=re.S
        )
        body = body.replace(toc_html, toc_numbered, 1)

    # sections pour les signets du PDF
    entries = []
    pattern = re.compile(r'<h([23]) id="([^"]+)">(.*?)</h\1>', re.S)
    for match in pattern.finditer(body):
        level = int(match.group(1)) - 1
        anchor = match.group(2)
        label = re.sub(r"<[^>]+>", "", match.group(3))
        label = re.sub(r"\s+", " ", label).strip()
        entries.append((level, label, anchor))

    html = f"""<!DOCTYPE html>
<html lang="fr">
<head>
<meta charset="utf-8">
<title>{title}</title>
<style>{CSS}</style>
</head>
<body>
{COVER}
<main>
{body}
</main>
</body>
</html>
"""
    return html, entries


def render(html_path: Path, pdf_path: Path) -> None:
    chrome = find_chrome()
    profile = WORKDIR / "chrome-profile"
    profile.mkdir(parents=True, exist_ok=True)
    cmd = [
        chrome,
        "--headless=new",
        "--disable-gpu",
        "--no-first-run",
        "--no-default-browser-check",
        "--no-pdf-header-footer",
        "--run-all-compositor-stages-before-draw",
        "--virtual-time-budget=5000",
        f"--user-data-dir={profile}",
        f"--print-to-pdf={pdf_path}",
        html_path.as_uri(),
    ]
    result = subprocess.run(cmd, capture_output=True, text=True, timeout=300)
    if not pdf_path.exists():
        sys.exit("Échec de Chrome :\n" + (result.stderr or "")[-2000:])


def page_map_of(pdf_path: Path) -> dict[str, int]:
    """Ancre -> numéro de page, via les destinations nommées produites par Chrome."""
    import pymupdf

    doc = pymupdf.open(pdf_path)
    mapping = {
        anchor: info["page"] + 1  # resolve_names() est 0-based, les pages s'affichent en 1-based
        for anchor, info in doc.resolve_names().items()
        if isinstance(info, dict) and info.get("page") is not None
    }
    doc.close()
    return mapping


def stamp(pdf_path: Path, entries: list, page_map: dict[str, int]) -> int:
    """Pied de page, pagination et signets. Retourne le nombre de signets."""
    import pymupdf

    doc = pymupdf.open(pdf_path)
    total = doc.page_count
    grey = (0.45, 0.48, 0.52)
    rule = (0.84, 0.87, 0.89)

    for index, page in enumerate(doc):
        if index == 0:
            continue
        rect = page.rect
        y = rect.height - 24
        page.draw_line(
            pymupdf.Point(42, y - 9), pymupdf.Point(rect.width - 42, y - 9), color=rule, width=0.5
        )
        page.insert_text(
            (42, y + 1),
            "Projet Web Application Haute Disponibilité — Notes de compréhension",
            fontsize=7.2,
            fontname="helv",
            color=grey,
        )
        label = f"{index + 1} / {total}"
        width = pymupdf.get_text_length(label, fontname="helv", fontsize=7.2)
        page.insert_text(
            (rect.width - 42 - width, y + 1), label, fontsize=7.2, fontname="helv", color=grey
        )

    bookmarks = []
    previous = 0
    for level, label, anchor in entries:
        page_no = page_map.get(anchor)
        if not page_no:
            continue
        level = 1 if not bookmarks else min(level, previous + 1)
        previous = level
        bookmarks.append([level, label, page_no])
    if bookmarks:
        doc.set_toc(bookmarks)

    tmp = pdf_path.with_suffix(".tmp.pdf")
    doc.save(tmp, garbage=4, deflate=True)
    doc.close()
    tmp.replace(pdf_path)
    return len(bookmarks)


def main() -> None:
    if not SRC.exists():
        sys.exit(f"Source introuvable : {SRC}")

    source = SRC.read_text(encoding="utf-8")
    WORKDIR.mkdir(parents=True, exist_ok=True)

    html_path = WORKDIR / "notes.html"
    raw_pdf = WORKDIR / "notes-raw.pdf"

    page_map: dict[str, int] = {}
    entries: list = []
    for attempt in range(1, 4):
        html, entries = build_html(source, page_map)
        html_path.write_text(html, encoding="utf-8")
        render(html_path, raw_pdf)
        measured = page_map_of(raw_pdf)
        print(f"  passe {attempt} : {len(measured)} ancres mesurées")
        if measured == page_map:
            break
        page_map = measured

    shutil.copyfile(raw_pdf, OUT)
    count = stamp(OUT, entries, page_map)

    import pymupdf

    doc = pymupdf.open(OUT)
    print(f"OK : {OUT.name} — {doc.page_count} pages, {OUT.stat().st_size / 1024:.0f} Ko, {count} signets")
    doc.close()


if __name__ == "__main__":
    main()
