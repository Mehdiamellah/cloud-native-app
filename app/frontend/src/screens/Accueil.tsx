// Page d'accueil — vue par les visiteurs avant connexion.
// Pitch + CTAs ; « Explorer » laisse le mode invite (Decouvrir est public).
import { Icone } from '../ui';
import type { IconeNom } from '../ui';

const ATOUTS: { icone: IconeNom; titre: string; texte: string }[] = [
  { icone: 'pin', titre: 'Fin kaynin les matchs?', texte: 'Les offres li 9rab menek (tries par distance)' },
  { icone: 'eclair', titre: 'Dir match f 30seconde', texte: "Lancer l'offre dialk sinn 9leb 3la les offres a proximité" },
  { icone: 'demandes', titre: 'confirmer lmatch ou khoud lcontact', texte: 'Numero kaytdebloqua apres confimation dial match' },
];

export default function Accueil({
  surConnexion,
  surInscription,
  surExplorer,
}: {
  surConnexion: () => void;
  surInscription: () => void;
  surExplorer: () => void;
}) {
  return (
    <main className="accueil">
      <div className="accueil-hero">
        <span className="boule accueil-boule" aria-hidden>⚽</span>
        <h1>Dber f fer9a</h1>
        <p className="accueil-slogan">Dber 3la fer9a tl3bou dedha nta ou s7abek</p>
      </div>

      <ul className="accueil-atouts">
        {ATOUTS.map((a) => (
          <li key={a.titre} className="carte">
            <Icone nom={a.icone} size={18} />
            <div>
              <strong>{a.titre}</strong>
              <p className="meta">{a.texte}</p>
            </div>
          </li>
        ))}
      </ul>

      <div className="accueil-ctas">
        <button className="btn vert grand" onClick={surInscription}>Saweb compte</button>
        <button className="btn grand" onClick={surConnexion}>Tconnecta</button>
      </div>

      <button className="accueil-explorer" onClick={surExplorer}>
        Explorer d'abord f mode invite →
      </button>
    </main>
  );
}
