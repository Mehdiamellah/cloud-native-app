// Cache volontairement neutralise : cette infrastructure n'a pas de Redis.
//
// L'interface est conservee telle quelle : les routes appellent toujours
// cacheAside() et invaliderOffres(). Sans cache, chaque lecture va
// directement a la source de verite (PostgreSQL), qui reste la reference.
//
// Brancher un cache plus tard = remplacer ce fichier. Aucune route a toucher.

export const TTL_OFFRES = 30; // conserve pour l'API des routes

export async function cacheAside<T>(
  _cle: string,
  _ttl: number,
  fetcher: () => Promise<T>
): Promise<T> {
  return fetcher();
}

export async function invaliderOffres(): Promise<void> {
  // Sans cache, il n'y a rien a invalider.
}
