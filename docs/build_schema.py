#!/usr/bin/env python3
"""
Génère docs/SCHEMA-ARCHITECTURE.svg puis .png

Schéma générique d'une application cloud-native : le cycle d'une requête
(du client qui initie jusqu'au résultat qui revient) et le plan de contrôle
Terraform qui construit l'infrastructure.

Usage :  python docs/build_schema.py
Prérequis : Chrome/Edge (rastérisation) — comme build_pdf.py.
"""

from __future__ import annotations

import html
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
SVG_OUT = HERE / "SCHEMA-ARCHITECTURE.svg"
PNG_OUT = HERE / "SCHEMA-ARCHITECTURE.png"

W, H = 2400, 1440

INK = "#1f2328"
TITLE = "#0b3d5c"
MUTED = "#5a7285"
BLUE = "#0b62a4"
GREEN = "#2e7d5b"
VIOLET = "#6b5b95"
AMBER = "#a8712a"
BORDER = "#cdd9e3"

F_BLUE = "#eff6fb"
F_GREEN = "#eef7f2"
F_VIOLET = "#f6f3fb"
F_AMBER = "#fdf7ee"
F_GREY = "#f7f9fb"

parts: list[str] = []


def add(s: str) -> None:
    parts.append(s)


def esc(s: str) -> str:
    return html.escape(s, quote=False)


def t(x, y, s, size=13, weight=400, fill=INK, anchor="start", ls=None):
    attrs = [f'x="{x}"', f'y="{y}"', f'font-size="{size}"',
             f'font-weight="{weight}"', f'fill="{fill}"']
    if anchor != "start":
        attrs.append(f'text-anchor="{anchor}"')
    if ls:
        attrs.append(f'letter-spacing="{ls}"')
    add(f'<text {" ".join(attrs)}>{esc(s)}</text>')


def tl(x, y, lines, size=12.5, lh=18, fill=MUTED, weight=400, anchor="start"):
    for i, line in enumerate(lines):
        t(x, y + i * lh, line, size=size, weight=weight, fill=fill, anchor=anchor)


def box(x, y, w, h, fill="#ffffff", stroke=BORDER, dash=None, r=12, sw=1.4):
    d = f' stroke-dasharray="{dash}"' if dash else ""
    add(f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{r}" ry="{r}" '
        f'fill="{fill}" stroke="{stroke}" stroke-width="{sw}"{d}/>')


def arrow(x1, y1, x2, y2, color=BLUE, dash=None, sw=2.2):
    d = f' stroke-dasharray="{dash}"' if dash else ""
    add(f'<line x1="{x1}" y1="{y1}" x2="{x2}" y2="{y2}" stroke="{color}" '
        f'stroke-width="{sw}" stroke-linecap="round"{d} '
        f'marker-end="url(#ar-{color.strip("#")})"/>')


def path(points, color=BLUE, dash=None, sw=2.2):
    d = "M " + " L ".join(f"{px} {py}" for px, py in points)
    da = f' stroke-dasharray="{dash}"' if dash else ""
    add(f'<path d="{d}" fill="none" stroke="{color}" stroke-width="{sw}" '
        f'stroke-linejoin="round" stroke-linecap="round"{da} '
        f'marker-end="url(#ar-{color.strip("#")})"/>')


def badge(cx, cy, n, color=BLUE, r=13):
    add(f'<circle cx="{cx}" cy="{cy}" r="{r}" fill="{color}"/>')
    t(cx, cy + 4.6, str(n), size=13, weight=700, fill="#ffffff", anchor="middle")


def chip(x, y, w, h, label, fill=F_GREEN, stroke="#a9cdb9", color=GREEN, size=11.5):
    add(f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{h / 2}" fill="{fill}" '
        f'stroke="{stroke}" stroke-width="1"/>')
    t(x + w / 2, y + h / 2 + 4, label, size=size, weight=600, fill=color, anchor="middle")


def pill(cx, cy, text, size=12.5, color=GREEN, weight=600, pad=14):
    w = len(text) * size * 0.52 + 2 * pad
    h = size * 2.0
    add(f'<rect x="{cx - w / 2}" y="{cy - h / 2}" width="{w}" height="{h}" '
        f'rx="{h / 2}" fill="#ffffff" stroke="#dfe8ee" stroke-width="1"/>')
    t(cx, cy + size * 0.36, text, size, weight, color, anchor="middle")


# ---------------------------------------------------------------- document ----
add(f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" '
    f'viewBox="0 0 {W} {H}">')

for color in (BLUE, GREEN, VIOLET, AMBER, MUTED):
    add(f'<marker id="ar-{color.strip("#")}" viewBox="0 0 12 12" refX="10" refY="6" '
        f'markerWidth="11" markerHeight="11" markerUnits="userSpaceOnUse" orient="auto">'
        f'<path d="M1,1 L11,6 L1,11 z" fill="{color}"/></marker>')

add('<style>text{font-family:"Segoe UI","Inter","Helvetica Neue",Arial,sans-serif;}'
    '</style>')
add(f'<rect x="0" y="0" width="{W}" height="{H}" fill="#ffffff"/>')

# ---------------------------------------------------------------- header ----
t(70, 76, "Architecture de référence d'une application cloud-native", 34, 700, TITLE)
t(70, 112, "Le cycle complet d'une requête — le client initie, l'infrastructure traite, "
           "le résultat revient — et le plan de contrôle qui construit tout.",
  16.5, 400, MUTED)

lx, tx = 1748, 1832
arrow(lx, 66, lx + 62, 66, BLUE)
t(tx, 71, "requête initiée par le client", 13, 500, MUTED)
arrow(lx, 92, lx + 62, 92, GREEN, dash="7 5")
t(tx, 97, "réponse renvoyée au client", 13, 500, MUTED)
arrow(lx, 118, lx + 62, 118, VIOLET)
t(tx, 123, "plan de contrôle (Terraform)", 13, 500, MUTED)

# ----------------------------------------------------- ① plan de contrôle ----
box(48, 150, 2304, 200, F_VIOLET, "#c3b6dd", dash="9 6", r=16, sw=1.6)
t(76, 184, "①  PLAN DE CONTRÔLE", 15, 700, VIOLET, ls=1.4)
t(292, 184, "l'infrastructure est décrite, comparée à la réalité, puis mémorisée",
  14, 400, "#7a6a9e")

ctrl = [
    ("CODE IaC", ["fichiers .tf — état voulu", "relu, versionné dans git", "aucun clic manuel"]),
    ("INIT", ["télécharge les providers", "lock : versions figées", "build reproductible"]),
    ("PLAN", ["interroge AWS en lecture", "calcule le diff réel", "n'écrit jamais rien"]),
    ("APPLY", ["appelle les API Create*", "respecte le graphe d'ordre", "crée / remplace / lie"]),
    ("STATE", ["mémoire : ressource ↔ id", "sans lui, plus de destroy", "à sauvegarder, idéalement distant"]),
]
bw, gap, by, bh = 266, 34, 212, 122
bx = 74
for i, (title, lines) in enumerate(ctrl):
    x = bx + i * (bw + gap)
    box(x, by, bw, bh, "#ffffff", "#c9bcdc", r=10, sw=1.3)
    t(x + 18, by + 30, title, 15.5, 700, VIOLET if i else TITLE)
    tl(x + 18, by + 55, lines, size=12, lh=17.5)
    if i < len(ctrl) - 1:
        arrow(x + bw + 4, by + bh / 2, x + bw + gap - 4, by + bh / 2, VIOLET, sw=2)

rx = 1570
box(rx, by, 2336 - rx, bh, F_GREEN, "#a9cdb9", r=10, sw=1.3)
t(rx + 20, by + 30, "= l'infrastructure réelle, ci-dessous", 15.5, 700, GREEN)
tl(rx + 20, by + 55,
   ["des dizaines de ressources, zéro création manuelle",
    "destroy rejoue le même graphe à l'envers",
    "« 70 ressources » dans ce projet-ci"],
   size=12, lh=17.5, fill="#3f6b58")

arrow(1200, 354, 1200, 398, VIOLET, sw=2.6)
t(1216, 381, "construit · met à jour · détruit", 13, 600, VIOLET)

# ------------------------------------------------------------ ② plan données ----
box(48, 405, 2304, 840, "#ffffff", "#dbe4ec", r=16, sw=1.6)
t(76, 439, "②  PLAN DE DONNÉES", 15, 700, BLUE, ls=1.4)
t(322, 439, "le trajet d'une requête : de l'utilisateur jusqu'aux données, et le retour du résultat",
  14, 400, "#5d7d95")

# ---- utilisateurs
box(70, 565, 260, 150, F_GREY, BORDER, r=12)
t(88, 591, "UTILISATEURS", 10.5, 700, MUTED, ls=1.3)
for i, label in enumerate(["Navigateur web", "Application mobile", "Client API / curl"]):
    y = 602 + i * 36
    box(84, y, 232, 30, "#ffffff", BORDER, r=8, sw=1)
    t(100, y + 20, label, 12.5, 500, INK)

# ---- DNS
box(400, 566, 260, 138, "#ffffff", BORDER, r=12)
t(418, 592, "DNS", 15.5, 700, TITLE)
tl(418, 616, ["résout le nom → adresse IP", "TTL : le client met en cache",
              "anycast : répond le plus près"], size=11.5, lh=17)
chip(414, 669, 232, 26, "une seule fois, puis en cache", F_BLUE, "#b7d3e6", BLUE, 10.5)

# ---- CDN
box(730, 565, 360, 145, "#ffffff", BORDER, r=12)
t(750, 592, "CDN / EDGE", 16, 700, TITLE)
tl(750, 615, ["TLS terminé au plus près du client", "sert les assets depuis son cache",
              "WAF / anti-DDoS possible"], size=11.5, lh=17)
chip(750, 674, 320, 25, "③ cache HIT → réponse immédiate", F_GREEN, "#a9cdb9", GREEN, 11)

# ---- stockage objet
box(730, 780, 360, 148, F_AMBER, "#e2c69a", r=12)
t(750, 807, "STOCKAGE OBJET", 15.5, 700, AMBER)
tl(750, 831, ["S3 / compatible : assets, uploads", "bucket privé, chiffré au repos",
              "cycle de vie : archive puis purge"], size=11.5, lh=17, fill="#7d5a25")
t(924, 752, "origine statique du CDN", 11, 600, AMBER)
arrow(910, 712, 910, 776, AMBER, sw=2)

# ---- VPC
box(1140, 500, 1192, 520, "#fbfdfe", "#7fb6d6", dash="10 6", r=14, sw=1.6)
t(1160, 527, "VPC — réseau isolé · 10.0.0.0/16 · 2 zones de disponibilité", 12.5, 700, BLUE)

box(1156, 540, 1160, 180, "#eaf2f9", "#b6cfe3", r=10, sw=1.2)
t(1174, 560, "SUBNETS PUBLICS", 10.5, 700, "#3d6d8f", ls=0.9)
t(2300, 560, "joignables depuis Internet", 10.5, 400, "#5d7d95", anchor="end")

box(1156, 735, 1160, 145, "#eef5f0", "#b9d3c4", r=10, sw=1.2)
t(1174, 755, "SUBNETS PRIVÉS", 10.5, 700, "#3f6b58", ls=0.9)
t(2300, 755, "aucune adresse publique", 10.5, 400, "#5d7d95", anchor="end")

# ALB
box(1172, 570, 400, 140, "#ffffff", "#9dc3dd", r=12)
t(1192, 596, "LOAD BALANCER (ALB)", 16, 700, TITLE)
tl(1192, 619, ["point d'entrée public, multi-AZ", "TLS + health checks",
               "répartit sur les cibles saines"], size=11.5, lh=17)
chip(1192, 676, 360, 24, "une adresse stable, des instances jetables", F_BLUE, "#b7d3e6", BLUE, 10.5)

# NAT
box(1600, 570, 190, 140, "#ffffff", BORDER, r=12)
t(1616, 596, "NAT GATEWAY", 14.5, 700, TITLE)
tl(1616, 619, ["sortie Internet", "contrôlée", "1 par AZ"], size=11.5, lh=17)
chip(1616, 676, 158, 24, "⑧ → Internet", F_BLUE, "#b7d3e6", BLUE, 11)

# ADMIN
box(1820, 570, 190, 140, "#ffffff", BORDER, r=12)
t(1836, 596, "ADMIN", 14.5, 700, TITLE)
tl(1836, 619, ["bastion ou tunnel", "SSM : zéro port", "ouvert"], size=11.5, lh=17)
chip(1836, 676, 158, 24, "sans clé .pem", F_BLUE, "#b7d3e6", BLUE, 11)

# EIC
box(2040, 570, 260, 140, "#ffffff", "#b9c9d6", dash="7 5", r=12, sw=1.2)
t(2056, 596, "TUNNEL SSH (option)", 14, 700, MUTED)
tl(2056, 619, ["EC2 Instance", "Connect Endpoint", "sans IP publique"], size=11.5, lh=17)

# APP A
box(1172, 765, 400, 103, "#ffffff", "#b9d3c4", r=12)
t(1192, 791, "APPLICATION · AZ-a", 15, 700, TITLE)
tl(1192, 814, ["conteneur + reverse proxy", "sans état · sonde /health"], size=11.5, lh=17)
chip(1192, 835, 200, 22, "remplaçable à tout moment", F_GREEN, "#a9cdb9", GREEN, 10.5)

# APP B
box(1600, 765, 400, 103, "#ffffff", "#b9d3c4", r=12)
t(1620, 791, "APPLICATION · AZ-b", 15, 700, TITLE)
tl(1620, 814, ["même image, même config", "montée par le user_data"], size=11.5, lh=17)
chip(1620, 835, 200, 22, "remplaçable à tout moment", F_GREEN, "#a9cdb9", GREEN, 10.5)

# autoscaling
box(2040, 765, 260, 103, F_GREEN, "#a9cdb9", r=12, sw=1.2)
t(2056, 791, "AUTO SCALING", 14, 700, GREEN)
tl(2056, 814, ["2 instances minimum", "4 au maximum", "seuils CPU / requêtes"],
   size=11.5, lh=17, fill="#3f6b58")

# stockage partagé
box(1172, 900, 1128, 100, "#ffffff", "#e0cba4", r=12)
t(1192, 926, "STOCKAGE PARTAGÉ", 14.5, 700, AMBER)
tl(1192, 949, ["NFS / EFS : /uploads, /data — monté sur toutes les instances",
               "les instances restent sans état : on peut en tuer une sans perdre de données"],
   size=11.5, lh=17, fill="#7d5a25")

# ---- flèches
arrow(330, 632, 396, 632, BLUE)
badge(365, 598, 1)

arrow(660, 632, 726, 632, BLUE)
badge(693, 598, 2)

arrow(1090, 632, 1168, 632, BLUE)
badge(1114, 598, 4)

arrow(1372, 710, 1372, 761, BLUE)
arrow(1520, 710, 1800, 761, BLUE)
badge(1396, 733, 5, r=12)

arrow(1372, 868, 1372, 897, AMBER, sw=2)
arrow(1790, 868, 1790, 897, AMBER, sw=2)
badge(1396, 883, 6, color=AMBER, r=12)

# retour de la réponse
path([(1172, 1022), (1172, 1040), (190, 1040), (190, 719)], GREEN, dash="9 6", sw=2.4)
badge(300, 1040, 7, color=GREEN, r=13)
pill(760, 1040, "la réponse (HTML / JSON / asset) redescend vers le client")

# ---- services managés
box(70, 1062, 2282, 148, "#fbfcfe", "#dbe4ec", r=12, sw=1.2)
t(88, 1086, "SERVICES MANAGÉS — joints en HTTPS à travers le NAT, hors du réseau privé",
  10.5, 700, MUTED, ls=0.9)

svc = [
    ("REGISTRE D'IMAGES", ["images versionnées, scannées", "pull authentifié par rôle IAM"]),
    ("SECRETS & CONFIG", ["Secrets Manager / SSM", "jamais de mot de passe dans le code"]),
    ("OBSERVABILITÉ", ["métriques · logs · traces", "4 alarmes, 1 tableau de bord"]),
    ("ALERTING", ["SNS → e-mail / Slack", "seuils et fenêtres d'évaluation"]),
    ("BASE DE DONNÉES", ["managée ou conteneurisée", "hors périmètre de ce projet"]),
]
cw, cgap = 438, 14
for i, (title, lines) in enumerate(svc):
    x = 86 + i * (cw + cgap)
    dashed = i == len(svc) - 1
    box(x, 1096, cw, 96, "#ffffff", "#d8c6a8" if dashed else BORDER, dash="7 5" if dashed else None,
        r=10, sw=1.2)
    t(x + 16, 1122, title, 13, 700, MUTED if dashed else TITLE, ls=0.6)
    tl(x + 16, 1146, lines, size=11, lh=15.5)

# ---------------------------------------------------------------- notice ----
t(70, 1264, "LES HUIT ÉTAPES D'UN ALLER-RETOUR", 12, 700, MUTED, ls=1.4)

steps_left = [
    "le client résout le nom (DNS) et garde l'adresse en cache",
    "il ouvre une connexion TLS et envoie sa requête HTTPS",
    "le CDN répond seul si l'objet est déjà dans son cache",
    "sinon il relaie vers l'origine : le load balancer public",
]
steps_right = [
    "le LB vérifie la santé des cibles et répartit la charge",
    "l'application traite, puis lit / écrit dans le stockage",
    "la réponse redescend ; les caches peuvent la resservir",
    "en parallèle, l'app sort par le NAT (registry, API tierces)",
]

for col, items, start in ((1, steps_left, 70), (2, steps_right, 1216)):
    for i, text in enumerate(items):
        y = 1298 + i * 28
        badge(start + 11, y - 5, (col - 1) * 4 + i + 1, color=MUTED, r=10)
        t(start + 30, y, text, 12.5, 400, "#37414a")

add("</svg>")

SVG_OUT.write_text("\n".join(parts), encoding="utf-8")
print(f"SVG : {SVG_OUT} ({SVG_OUT.stat().st_size / 1024:.0f} Ko)")

CHROME = [
    r"C:\Program Files\Google\Chrome\Application\chrome.exe",
    r"C:\Program Files (x86)\Google\Chrome\Application\chrome.exe",
    r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
    r"C:\Program Files\Microsoft\Edge\Application\msedge.exe",
]
exe = next((c for c in CHROME if Path(c).exists()), None) or shutil.which("chrome") or shutil.which("msedge")
if not exe:
    sys.exit("Chrome/Edge introuvable : SVG généré, PNG impossible.")

profile = Path(tempfile.gettempdir()) / "opencode" / "schema-profile"
profile.mkdir(parents=True, exist_ok=True)

cmd = [
    exe, "--headless=new", "--disable-gpu", "--no-first-run", "--no-default-browser-check",
    "--hide-scrollbars", "--force-device-scale-factor=2",
    f"--window-size={W},{H}",
    f"--screenshot={PNG_OUT}",
    f"--user-data-dir={profile}",
    SVG_OUT.as_uri(),
]
res = subprocess.run(cmd, capture_output=True, text=True, timeout=180)
if not PNG_OUT.exists():
    sys.exit("Échec Chrome :\n" + (res.stderr or "")[-1500:])

from pymupdf import open as fitz_open  # noqa: E402

pix = fitz_open(PNG_OUT)
print(f"PNG : {PNG_OUT} — {pix[0].rect.width:.0f}x{pix[0].rect.height:.0f} px, "
      f"{PNG_OUT.stat().st_size / 1024:.0f} Ko")
