// Shell : barre du haut, écran courant, tab bar 4 onglets, toasts.
import { useEffect, useState, type ReactNode } from 'react';
import { api, getToken, setToken } from './api';
import type { Profil } from './types';
import { Icone, Toasts, toast, Chargement, type IconeNom } from './ui';
import Auth from './screens/Auth';
import Accueil from './screens/Accueil';
import Decouvrir from './screens/Decouvrir';
import Proposer from './screens/Proposer';
import Demandes from './screens/Demandes';
import EcranProfil from './screens/Profil';

type Route = 'decouvrir' | 'proposer' | 'demandes' | 'profil';

const ONGLETS: { id: Route; libelle: string; icone: IconeNom; protege?: boolean }[] = [
  { id: 'decouvrir', libelle: 'chouf', icone: 'chercher' },
  { id: 'proposer', libelle: '9ad match', icone: 'eclair', protege: true },
  { id: 'demandes', libelle: 'offres', icone: 'demandes', protege: true },
  { id: 'profil', libelle: 'profil', icone: 'profil', protege: true },
];

export default function App() {
  const [route, setRoute] = useState<Route>('decouvrir');
  const [user, setUser] = useState<Profil | null>(null);
  const [boot, setBoot] = useState(() => Boolean(getToken()));
  const [authOuvert, setAuthOuvert] = useState(false);
  const [modeAuth, setModeAuth] = useState<'login' | 'inscription'>('login');
  const [accueilVu, setAccueilVu] = useState(false); // le splash ne se représente pas après « Explorer »

  useEffect(() => {
    if (!getToken()) { setBoot(false); return; }
    api.profilMoi()
      .then((r) => setUser(r as unknown as Profil))
      .catch(() => setToken(null)) // token expiré → invité
      .finally(() => setBoot(false));
  }, []);

  const connecter = (p: Profil) => {
    setUser(p);
    setAuthOuvert(false);
    setAccueilVu(true);
    toast(`Marehba ${p.nom.split(' ')[0]} ! ⚽`);
  };

  const deconnecter = () => {
    setToken(null);
    setUser(null);
    setRoute('decouvrir');
    setAccueilVu(false); // retour au splash au prochain passage invité
    toast('Bslama. Nchoufouk f terrain 👋');
  };

  const connecte = user !== null;
  const ongletProtege = ONGLETS.find((o) => o.id === route)?.protege ?? false;
  const montrerAuth = !connecte && (authOuvert || ongletProtege);
  const splash = !boot && !connecte && !accueilVu && !montrerAuth;

  let contenu: ReactNode;
  if (boot) {
    contenu = <Chargement texte="Reprise de ta session…" />;
  } else if (splash) {
    contenu = (
      <Accueil
        surConnexion={() => { setModeAuth('login'); setAuthOuvert(true); }}
        surInscription={() => { setModeAuth('inscription'); setAuthOuvert(true); }}
        surExplorer={() => setAccueilVu(true)}
      />
    );
  } else if (montrerAuth) {
    contenu = <Auth surConnexion={connecter} modeInitial={modeAuth} />;
  } else {
    switch (route) {
      case 'decouvrir':
        contenu = <Decouvrir connecte={connecte} allerConnexion={() => setAuthOuvert(true)} />;
        break;
      case 'proposer':
        contenu = <Proposer />;
        break;
      case 'demandes':
        contenu = <Demandes />;
        break;
      case 'profil':
        contenu = <EcranProfil surDeconnexion={deconnecter} />;
        break;
    }
  }

  return (
    <div className="app">
      <header className="topbar">
        <span className="boule" aria-hidden>⚽</span>
        <div>
          <h1>Dber f fer9a</h1>
          <p className="baseline">dber f fer9a, fixer lwe9t &amp; l3eb match dialk</p>
        </div>
        {!boot && !montrerAuth && !connecte && !splash && (
          <button className="btn mini vert pousse" onClick={() => { setModeAuth('login'); setAuthOuvert(true); }}>Connexion</button>
        )}
        {!boot && !montrerAuth && connecte && (
          <button className="btn mini fantome pousse" onClick={() => setRoute('profil')}>Mon profil</button>
        )}
      </header>

      {contenu}

      {!boot && !splash && (
        <nav className="tabbar" aria-label="Navigation principale">
          {ONGLETS.map((o) => (
            <button key={o.id} className="tab" aria-current={route === o.id} onClick={() => setRoute(o.id)}>
              <Icone nom={o.icone} />
              <span>{o.libelle}</span>
            </button>
          ))}
        </nav>
      )}

      <Toasts />
    </div>
  );
}
