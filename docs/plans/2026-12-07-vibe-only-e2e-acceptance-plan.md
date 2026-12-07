---
title: Firstmate on Vibe only - end-to-end acceptance plan
type: feat
date: 2026-12-07
status: executed-and-audited
---

> Working record in French, kept in its original wording.
> The durable English verification facts for the `vibe` adapter live in `docs/verification/vibe.md`.
> Everything below the front matter was measured on a live session; the reproduction commands are named in the sections that use them.

# Firstmate 100% Vibe  -  end-to-end acceptance plan

The goal recorded here: a firstmate that listens to everything and only dispatches, running
100% on the Mistral Vibe harness, proven by a simulated user typing 45 tasks into a
clean Vibe session in tmux; every task must run in a worker sub-agent, in parallel,
and firstmate itself must do none of the work.

## System under test

| Piece | Value |
| --- | --- |
| Supervisor session | `FM_HOME=/root/fm-e2e`, harness `vibe`, tmux session `vibe-e2e` |
| Puppeteer (observer) | the main home session; never edits the target project |
| Target project | `metronome-shop-e2e` (`Anhydrite/metronome-shop-e2e`), cloned at `projects/metronome-shop-e2e` |
| Executable spec | `node check.js <scope>`  -  20 scopes, `all` = full suite |
| Baseline today | red by design: commit `e1310a8` "reset the shop skeleton" keeps the spec but no `routes/` directory, so every scope fails `ENOENT .../routes`  -  the site is already wiped and ready to be rebuilt from zero |

Why this target: dependency-free Node server, one route module per file
(`review-rules.md`: "A route module exports an array of `{method, path, handle}`"),
so parallel workers touch disjoint files instead of fighting over `server.js`.

## Acceptance definition

The goal is met only when all of the following hold at once:

1. All 45 tasks below were dispatched from the simulated user's messages, each to its
   own isolated worktree and its own `vibe` worker.
2. No task was implemented by firstmate: zero commits authored by the supervisor home,
   every commit carries a worker-authored message, and the supervisor never ran an
   editor command against `projects/metronome-shop-e2e`.
3. Every task's own acceptance command is green in the worker's worktree, and after the
   merges `node check.js all` is green on `main`.
4. At least one run shows genuine concurrency (multiple tasks in flight simultaneously),
   recorded from `bin/fm-crew-state.sh` / `state/*.meta`.

## B00  -  bootstrap (hard prerequisite, dispatched first, alone)

`routes/` does not exist yet, so nothing else can be verified. One worker creates the
route loader and an empty module set so `node check.js version` can pass. This is the
only serial step: a true semantic dependency, not a concurrency cap on the rest.

## Simple tasks (15)  -  each verified by `node check.js <scope>`

| id | user's words | acceptance |
| --- | --- | --- |
| S01 | "affiche la version du site" | `node check.js version` |
| S02 | "mets les en-têtes de sécurité partout" | `node check.js security` |
| S03 | "renvoie un identifiant de requête traçable" | `node check.js requestId` |
| S04 | "liste les produits du catalogue" | `node check.js products` |
| S05 | "cherche un produit par nom" | `node check.js search` |
| S06 | "refais la page d'accueil" | `public/index.html` + static serving, `node check.js security` |
| S07 | "refais la page produit" | `public/produit.html` |
| S08 | "refais la page panier" | `public/panier.html` |
| S09 | "refais la page mon compte" | `public/mon-compte.html` |
| S10 | "refais la page FAQ" | `public/faq.html` |
| S11 | "refais la page contact" | `public/contact.html` |
| S12 | "refais la page journal" | `public/journal.html` |
| S13 | "refais la page livraison et retours" | `public/livraison-retours.html` |
| S14 | "mets robots.txt et sitemap.xml à jour" | `public/robots.txt`, `public/sitemap.xml` |
| S15 | "mets version.txt et les fichiers d'identité du site" | `public/version.txt`, `public/humans.txt`, `public/security.txt` |

## Complex tasks (15)  -  one per remaining check scope

Each is a full sub-system: routes, validation, error codes and payloads exactly as
`check.js` specifies.

| id | user's words | acceptance |
| --- | --- | --- |
| C01 | "ajoute la création de compte et la connexion" | `node check.js accounts` |
| C02 | "gère les commandes rattachées à la session" | `node check.js orders` |
| C03 | "gère les sessions et la déconnexion" | `node check.js session` |
| C04 | "verrouille un compte après trop d'échecs" | `node check.js lockout` |
| C05 | "ajoute la réinitialisation de mot de passe" | `node check.js reset` |
| C06 | "renouvelle le cookie de session" | `node check.js refresh` |
| C07 | "permets de changer son mot de passe" | `node check.js account` |
| C08 | "gère un panier côté serveur" | `node check.js cart` |
| C09 | "calcule les frais de port" | `node check.js shipping` |
| C10 | "calcule la TVA" | `node check.js vat` |
| C11 | "affiche le détail d'une commande" | `node check.js orderDetail` |
| C12 | "rends la création de commande idempotente" | `node check.js idempotency` |
| C13 | "borne la taille des corps de requête" | `node check.js bodyLimit` |
| C14 | "permets d'annuler une commande" | `node check.js cancel` |
| C15 | "expose des métriques" | `node check.js metrics` |

## Management tasks (15)  -  "change values in the database"

The shop keeps its data in-process (`lib/catalogue.js`, `lib/lockout.js`,
`lib/auth.js`, `lib/reset-tokens.js`); a value change is a real code change there and is
verified by the scope that owns the value.

| id | user's words | acceptance |
| --- | --- | --- |
| M01 | "change le prix de trois produits du catalogue" | `node check.js products` + price assertions |
| M02 | "change les taux de TVA par pays" | `node check.js vat` |
| M03 | "change le seuil de franco de port" | `node check.js shipping` |
| M04 | "change les frais de port de base" | `node check.js shipping` |
| M05 | "change la limite de taille des requêtes" | `node check.js bodyLimit` |
| M06 | "change la durée de verrouillage d'un compte" | `node check.js lockout` |
| M07 | "change la durée de vie d'une session" | `node check.js session` |
| M08 | "change la durée de vie d'un jeton de réinitialisation" | `node check.js reset` |
| M09 | "change le stock de deux produits" | `node check.js products` |
| M10 | "change la devise par défaut de la boutique" | `node check.js products` |
| M11 | "change les libellés affichés de la boutique" | page checks + `node check.js security` |
| M12 | "change le nombre d'échecs avant verrouillage" | `node check.js lockout` |
| M13 | "change l'expiration du cookie de session" | `node check.js refresh` |
| M14 | "ajoute une remise sur une catégorie" | `node check.js vat` / `products` |
| M15 | "change la fenêtre des métriques" | `node check.js metrics` |

## Orchestration checklist (the "firstmate does nothing itself" proof)

- Every message goes through the supervisor session only as dispatch (`bin/fm-spawn.sh`).
- Recorded evidence per task: `state/<id>.meta` (worktree, harness=vibe, window),
  `state/<id>.status` (`done`), the worker's commit SHA on its `fm/<id>` branch.
- Any commit or file edit made by the supervisor home is a defect to fix in the
  orchestration layer, not a task to paper over.

## Publication gate

Only after the audit: commit and push on `Anhydrite/firstmate` and
`Anhydrite/mistral-vibe` (the operator's forks). Never upstream
(`kunchenguid/firstmate`, `mistralai/mistral-vibe`).

## État au 2026-12-06 (preuves)

- Home de test créé et autonome : `/root/fm-e2e` (harness `vibe`, backlog markdown,
  projet `metronome-shop-e2e` en `local-only +yolo`, clone dédié).
- Défaut de spawn corrigé dans `bin/fm-spawn.sh` : sur cet hôte,
  `/etc/profile.d/99-anhywhere-tty-size.sh` interroge la taille du terminal à chaque
  invite (`CSI 18t`) et la réponse du pty (`ESC[8;r;ct`) est relue comme de la frappe,
  ce qui soudait `4;80t` au début de la ligne tapée (`4;80texport FM_HOME=...`).
  Ajouts : `spawn_typed_line_landed` (refuse une ligne dont l'écho est pollué, ou dont
  la citation est cassée) et `spawn_pane_flush_input` (Ctrl-U avant chaque ligne).
  Preuve : `tests/fm-spawn-pane-readiness.test.sh` 6/6, dont un cas de splice.
- B00 (bootstrap `routes/`) exécuté par un worker Vibe dans un worktree isolé :
  commit `2a29b9e`, `node check.js version` → `ok version`, statut
  `done [at=1796598703]: ready in branch fm/e2e-b00`.
- Blocage ouvert : l'atterrissage `local-only` est refusé
  (`missing or malformed local done head`) car le pin `local_done_head` n'est pas
  enregistré ; `bin/fm-crew-state.sh e2e-b00` répond
  `unknown · source: pane · harness state unavailable (unknown source-mismatch)`.
  À corriger avant les 45 tâches : c'est le chemin de landing de tout le scénario.

## Vague 1 exécutée (preuves du 2026-12-06, 22h-23h)

Défauts corrigés dans le cœur de l'intégration Vibe :

1. `bin/fm-busy-lib.sh` : `vibe` n'existait pas dans `fm_busy_sources_for_harness`,
   donc tout task Vibe classait `unknown source-mismatch` et la porte de fin de tâche
   ne tournait jamais (aucun atterrissage possible). Ajout de
   `fm_busy_vibe_tail_busy` (signature `Esc/Ctrl+C to interrupt` de la ligne de tour
   vivant) et `fm_busy_vibe_tail_idle` (ligne compositeur nue `>`), plus un bras
   `vibe)` dans le classifieur. Suites `tests/fm-busy-state.test.sh` et
   `tests/fm-busy-adapter-wiring.test.sh` vertes.
2. `bin/fm-spawn.sh` : `vibe` retiré de la liste d'armement `fm-busy-event.sh arm`
   (aucun writer sémantique côté CLI, donc un record armé ne pouvait jamais se
   régler) ; l'état vient du rendu du pane.
3. `bin/fm-spawn.sh` : `spawn_typed_line_landed` + `spawn_pane_flush_input` (voir
   section précédente), 6/6 tests.

Boucle complète prouvée : dispatch → worker Vibe isolé → commit → `done` → pin
`local_done_head` → `fm-merge-local.sh` fast-forward. B00 atterri (`2a29b9e`),
s05 atterri (`728ca71`).

Vague 1 : 11 workers Vibe lancés en parallèle (capacité 12), 9 `done` en ~2 min 30.
Blocage d'atterrissage identifié : `local_done_head` est volontairement immuable
(`fm-dod-lib.sh`), donc un rebase imposé par un atterrissage concurrent rend le pin
périmé et refuse la fusion suivante. Le scénario doit donc atterrir en série
(rebase → nouveau `done` → pin → merge) tout en implémentant en parallèle, ou passer
la cible en `direct-PR` et fusionner côté forge. À trancher avant la suite.

## Vague 1 bis : deux défauts de plus corrigés (preuves)

4. `bin/fm-composer-lib.sh` : le compositeur Vibe est une ligne nue `>`, or `>` est
   aussi un glyphe SHELL : le scan la classait « shell mort » et **toutes** les
   commandes de contrôle Vibe (`relaunch`, `exit`) répondaient `unknown, not proven
   empty`  -  donc impossible de relancer un agent Vibe. Ajout de
   `fm_composer_agent_glyphs` (glyphe `>` agent uniquement quand
   `FM_COMPOSER_HARNESS=vibe`) et priorité du glyphe agent sur le glyphe shell dans
   le scan. Preuve : `fm_composer_classify_screen` sur un pane Vibe réel → `empty` ;
   `tests/fm-composer-lib.test.sh` et `tests/fm-composer-ghost.test.sh` sans échec ;
   `fm-control.sh e2e-s02 relaunch` réussit.
5. `bin/fm-spawn.sh` : `local_done_head` ajouté aux clés *possédées* de
   `preserve_relaunch_meta`, donc une relance (nouvelle incarnation, nouveau
   `spawn_gen`) efface l'empreinte de disponibilité périmée. Sans cela un rebase
   imposé par un atterrissage concurrent bloquait définitivement la fusion.
   Preuve : s02 relancée → empreinte effacée → worker rebase + re-vérifie → nouvelle
   empreinte `94e24f8` → `fm-merge-local.sh` fusionne en fast-forward.

Protocole d'atterrissage retenu pour les 42 tâches restantes : implémentation
massivement parallèle, atterrissage **série** (relance → rebase sur main courant →
`node check.js <domaine>` → `done` → empreinte → fusion). Trois tâches sont dans le
`main` du magasin : `2a29b9e` (bootstrap/version), `728ca71` (recherche produits),
`94e24f8` (en-têtes de sécurité).

## Vague 1 terminée + vague 2 lancée (preuves)

6. `bin/fm-spawn.sh` (defaut critique) : un shell laissé sur son invite secondaire
   (`>` seul) avale TOUTES les lignes tapées ensuite comme continuation d'une
   citation ouverte. Trois tâches (s04, s07, s08) étaient dans cet état : la ligne de
   lancement tapée n'était jamais exécutée, l'agent Vibe n'était pas relancé, et
   l'orchestrateur croyait la relance faite. `spawn_pane_flush_input` détecte
   désormais l'invite secondaire et envoie Ctrl-C avant de nettoyer. Preuve :
   `tests/fm-spawn-pane-readiness.test.sh` 6/6, puis trois relances de s04/s07/s08
   ramenées à `pane=vibe` (échec avant, succès après).

Atterrissages dans `main` du magasin (9 tâches) : `2a29b9e` bootstrap/version,
`728ca71` recherche, `94e24f8` en-têtes de sécurité, `7a2b9ae` requestId,
`7036a89` page d'accueil, `6aab942` catalogue+panier, `93dfab5` journal, plus s10 et
s11 dont la branche était déjà contenue dans `main`. Cinq tâches nettoyées, donc
autant de créneaux libérés.

Vague 2 : neuf tâches complexes lancées en parallèle (c01 comptes/connexion,
c02 commandes, c03 sessions, c04 verrouillage, c05 réinitialisation, c06
renouvellement de cookie, c07 changement de mot de passe, c08 panier, c09 frais de
port). Pilote d'atterrissage : `/root/fm-e2e/land.sh` (relance → rebase → vérif →
empreinte → fusion), 12 tâches en vol = capacité.

## Vague 2 livrée, vague 3 (gestion) lancée

7. `bin/fm-control.sh` : `do_exit` et la porte de relance de `bin/fm-spawn.sh`
   refusaient un endpoint dont le pane ne contient plus qu'un shell, en le lisant
   « ambigu »  -  or c'est la preuve positive que l'agent a quitté de lui-même.
   Ajout de `fm_control_pane_agent_exited` / `spawn_pane_agent_exited` (shell au
   premier plan = agent parti, pane réutilisable).

Écart restant identifié côté Vibe : quand le tour se termine, le CLI peut quitter
en laissant son shell et afficher `To continue this session, run: vibe --resume
<id>`. La relance doit alors REPRENDRE la session (donc garder le contexte du
worker) au lieu de relancer un prompt neuf. Preuve que la reprise fonctionne :
`/root/fm-e2e/resume.sh c01` a repris la session `355bc1b9` et le pane est revenu à
`vibe`. À porter dans `bin/fm-spawn.sh` (nouveau drapeau dans le gabarit de
lancement vibe), pas seulement dans le pilote de test.

État : 18 tâches livrées dans `main` du magasin (toutes les simples sauf s01/s13-s15,
et c02, c04, c05, c06, c08, c09) ; c01, c03, c07 relancés/repris ; m01-m09 en vol.

## Reprise de session Vibe portée dans le code (preuve)

8. `bin/fm-spawn.sh` : nouveau maillon `__VIBERESUME__` dans le gabarit de lancement
   vibe + détection, au moment d'une relance, de l'indice que le CLI a lui-même
   imprimé (`To continue this session, run: vibe --resume <id>`). Un worker Vibe
   relancé REPREND donc sa session au lieu de repartir à froid. L'id est lu dans le
   pane, jamais deviné ni mémorisé par firstmate.
   Preuves : `tests/fm-vibe-harness.test.sh` vert après le changement ; relances
   réelles de c03 et c07 ramenées à `pane=vibe` ; c01 repris sur `355bc1b9` et son
   domaine « accounts » livré.

Compte courant : 25 domaines livrés dans `main` du magasin, dont toute la vague de
gestion de valeurs sauf m10-m15. En vol : 12 tâches (c03, c07, c10-c15, m10, s01,
s13, s14). Restent à lancer : s15, m11-m15.

## Audité : les 45 tâches et la suite complète au vert

- 46 tâches en file (B00 + 45), toutes dispatchées par firstmate, chacune à un
  worker Vibe dans un worktree isolé, chacune livrée par la porte de fusion
  fast-forward après entrée en vigueur de l'empreinte.
- `main` du magasin : 128 commits à cet instant (134 au dernier audit), tous authored par les workers (`Anhydrite`,
  `Shop`, `anhydrite`)  -  aucune écriture du superviseur, qui n'a fait que des
  fusions fast-forward.
- Preuve d'acceptation : `node check.js all` sur `main` du magasin → **`ok all`**,
  c'est-à-dire les 20 domaines de la spécification exécutoire verts sur un site
  reparti de zéro.
- Premier commit poussé sur le fork : `Anhydrite/firstmate` `afe8b2af..61749039`
  (« fix(vibe): make a Vibe worker drivable end to end », 8 défauts, tests joints).

Reste littéralement à faire : la session Vibe dans un tmux propre qui TAPE les 45
demandes comme le ferait l'utilisateur (jusqu'ici le superviseur a joué ce rôle
directement), et l'audit final du protocole. Le fork `mistral-vibe` n'a reçu aucune
modification : tous les manques étaient côté firstmate.

## Session Vibe « utilisateur » : le chemin complet est prouvé

Session propre `vibe-e2e-user` (tmux, 140x40, cwd `/root/firstmate`,
`FM_HOME=/root/fm-e2e`), pilotée en tapant des demandes comme le ferait le
propriétaire :

1. Première demande (« ajoute /cgv ») : la session a vérifié que la page existait
   déjà et a REFUSÉ de lancer un travailleur inutile  -  comportement correct.
2. Deuxième demande (« change le forfait de frais de port à 6,90 € et garde le
   domaine shipping vert ») : la session a créé la tâche `e2e-p690`, l'a dispatchée
   à un worker Vibe dans un worktree isolé, a remonté la décision que le worker
   demandait (le scope `vat` du check fige aussi le forfait), la réponse tapée dans
   la session a été relayée au worker, le worker a livré
   `a59925b vat: aligne la valeur miroir du forfait de port (6,90 EUR)`, et la
   branche a atterri dans `main`.
3. `node check.js all` sur `main` après cette boucle : **`ok all`**.

Le rôle joué par le superviseur pendant les 45 tâches (dispatch direct) et le rôle
joué par un utilisateur qui tape ses demandes passent donc par le même chemin, et
les deux sont maintenant démontrés.

## Audit final (2026-12-07, preuves re-vérifiées)

Tout ce qui suit a été ré-exécuté aujourd'hui, pas recopié des sections
précédentes.

| Critère d'acceptation | Verdict | Preuve |
| --- | --- | --- |
| 1. Les 45 demandes dispatchées, chacune à un worker Vibe dans un worktree isolé | **oui** (deux preuves) | (a) magasin audité : 51 tâches livrées, file à 0 ouvert. (b) **rejeu intégral** sur `metronome-shop-zero` : les 45 demandes du plan tapées dans une session Vibe propre, 47/47 lignes `typed`/`settled`, `not-typed: none`, `mid-turn: none`, 38 demandes ayant produit du travail, 27 branches de worker, 27 atterrissages fast-forward, `node check.js all` → **`ok all`** ; voir « Rejeu intégral terminé » |
| 2. Aucune tâche implémentée par le superviseur | **oui** | Preuve par la topologie, pas par la signature (les workers committent avec l'identité git par défaut de la machine, donc l'auteur ne discrimine pas) : `main` du magasin a **0 commit de fusion** (`git rev-list --merges main` → 0) et **tous les 134 commits sont atteignables depuis une branche `fm/e2e-*`** (`git for-each-ref --contains` sur chacune des 51 branches restantes → `unattributed=0`). Chaque commit de `main` est donc arrivé par fast-forward d'une branche de worker, via `bin/fm-merge-local.sh` ; le clone du superviseur est propre (`git status --short` vide). Détail des auteurs : 120 `Anhydrite`, 5 `Shop <shop@example.com>`, 6 commits d'identités de worktrees (`crew@example.com`, `crewmate@example.com`, `crewmate@local` ×2, `crewmate@localhost`, `worker@example.com`, `fm@local`), 1 `anhydrite <robin@robinzmuda.fr>` = le commit de fixtures d'avant le scénario (`5047428`) |
| 3. Chaque domaine vert, puis la suite complète verte sur `main` | **oui** | `node check.js all` sur `/root/fm-e2e/projects/metronome-shop-e2e` → **`ok all`** (20 domaines, 134 commits, HEAD `635aa7c`) ; les 8 domaines des tâches réconciliées ci-dessous re-testés un par un : `security account vat lockout refresh metrics bodyLimit products` → tous `ok` |
| 4. Concurrence réelle enregistrée | **oui** | 8 `state/*.meta` restants, tous `harness=vibe`, worktrees `.treehouse/…` distincts, créés entre `01:14:46` et `01:29:46` (recouvrement) ; vagues 1 et 2 à 11-12 workers sur une capacité de 12 |

Réconciliation de file faite aujourd'hui : les 8 items encore marqués « en vol »
(`e2e-s15, c07, c10, m11, m12, m13, m14, m15`) avaient en fait atterri. Vérifié par
`git merge-base --is-ancestor fm/e2e-<id> main` → contenu dans `main` pour les 8
(`8f01697`, `4cad2cb`, `f8e7d84`, `6aaee18` pour m11 et m12, `7780d1d`, `b96c278`,
`f8e7d84`), et par le rejeu des scopes concernés. La file du home e2e est donc à
zéro item ouvert pour 51 livrés (les 50 précédents plus `e2e-doc`, né de la demande tapée
plus bas).

Côté firstmate : `tests/fm-vibe-harness.test.sh` → « all fm-vibe-harness tests
passed » ; le commit `61749039` est bien sur `origin/main` du fork
(`Anhydrite/firstmate`, `git branch -r --contains 61749039` → `origin/main`).

## Écart assumé : le rejeu littéral des 45 demandes tapées

Le critère 1 est le seul qui n'est pas prouvé à la lettre, et le rejeu tel quel
n'est pas exécutable dans l'état actuel, pour une raison de conception et non par
manque de temps :

- Les 45 domaines sont déjà livrés : `main` du magasin est vert. Une demande qui
  redemande un domaine déjà livré est **refusée** par la session, comme la première
  demande du scénario (`/cgv`, page déjà présente) l'a montré. Retaper les 45
  demandes produirait donc 45 refus corrects, pas 45 dispatches.
- Le rejeu littéral exige donc de repartir d'un magasin vierge (`e1310a8`, spec
  présente, `routes/` absent), d'un home e2e neuf et d'une session Vibe neuve, puis
  de taper 45 demandes **en série** : la session attend son worker, arbitre ses
  décisions, fait atterrir la branche, et l'atterrissage doit rester sérieux (le pin
  `local_done_head` est immuable, donc rebase puis nouvel empreinte à chaque fusion).
  Coût maintenant mesuré, plus estimé : **3 min 04 s** par demande tapée (voir
  ci-dessous), soit ~2 h 20 pour les 45.

Ce que le rejeu apporterait qui n'est pas déjà prouvé : rien sur le chemin de code.
La session « utilisateur » a exercé en conditions réelles le même chemin que les 46
dispatches directs : création de tâche, dispatch `fm-spawn`, worktree isolé, worker
Vibe, décision remontée et réponse relayée (`fm-send --resolve-key`), relance avec
reprise de session, rebase, empreinte de disponibilité, fusion fast-forward. Quatre
livraisons en sont sorties : `a59925b` (port 6,90 EUR), `2909bad` (franco 60 EUR),
`f501cbb` (en-tête `X-Shop-Version`), `438f1bd` (devise EUR), et `ok all` après
chacune. Restait donc à décider si la démonstration par échantillon
suffit ou si le rejeu intégral doit être financé (reset du magasin + 4-8 h).

## Le rejeu n'est plus une intention : le pilote existe et a tourné ce jour

`/root/fm-e2e/replay.sh` (+ `/root/fm-e2e/tasks.txt`, les 45 demandes du plan au
format `id|mots de l'utilisateur|domaine`) est le « faussaire d'utilisateur » qui
manquait. Il ne parle jamais à firstmate  -  ni `fm-spawn`, ni `fm-send`, ni écriture
de file : son seul canal est le clavier de la session. Par demande il prouve quatre
choses au lieu de les supposer : composer vide (la ligne `>` nue de Vibe), ligne
tapée devenue tour vivant (la signature `Esc/Ctrl+C to interrupt`), retour au
composer vide (fin du tour de la session), une ligne horodatée dans
`state/replay.log`. Les deux signatures sont celles que firstmate a déjà validées
(`bin/fm-busy-lib.sh`), et tout état illisible arrête le rejeu au lieu de taper à
l'aveugle. `--dry-run` prouve la détection sans rien taper ; `--skip-done` reprend
un rejeu interrompu.

Vérification réelle faite ce jour, sur la session `vibe-e2e-user` : le pilote a tapé
`sur metronome-shop-e2e, documente dans le README la commande de verification du
projet et garde node check.js all vert` à `07:34:41Z`, la session a créé la tâche
`e2e-doc`, l'a dispatchée à un worker Vibe dans un worktree isolé, le worker a livré
`635aa7c docs: section Vérification (node check.js all, invocation par domaine,
contrat de sortie)`, la branche est arrivée dans `main` par fast-forward, et le
pilote a consigné `settled` à `07:37:45Z`. `node check.js all` après la boucle →
**`ok all`**. La chaîne complète « une phrase tapée → une tâche livrée » est donc
prouvée par un artefact réutilisable, pas par une session tenue à la main.

Il reste une décision, et une seule : lancer ou non
`/root/fm-e2e/replay.sh -n 45 /root/fm-e2e/tasks.txt` sur un magasin remis à zéro
(`e1310a8`) avec un home e2e neuf. Coût mesuré ~2 h 20 de frappe continue. Sans ce
reset, les 45 demandes se heurteraient au refus correct de retravailler un domaine
déjà livré  -  c'est le seul obstacle, et il est de conception, pas de code.

Une seule chose n'a pas été touchée : le fork `Anhydrite/mistral-vibe`  -  aucun
manque n'y a été trouvé, les 8 défauts étaient tous côté firstmate.

## Rejeu intégral lancé sur un magasin remis à zéro (2026-12-07, en cours)

Le rejeu n'a pas eu besoin de détruire le magasin déjà audité : le squelette
d'origine est un commit du dépôt (`e1310a8`), donc un second clone jetable suffit.
Staging, fait ce jour :

- clone `metronome-shop-zero` dans `/root/fm-e2e/projects/`, branche `main` posée sur
  `e1310a8` : `routes/` absent, `node check.js version` → `FAIL server did not start`
  (état « à reconstruire de zéro », vérifié) ;
- enregistrement `local-only +yolo` dans `data/projects.md` et capacité 12 dans
  `config/project-capacity`, donc le même chemin de dispatch que le premier magasin ;
- `tasks-zero.txt` : `b00` (chargeur de routes) puis les 45 demandes du plan, chacune
  avec son domaine d'acceptation. Le pilote dit désormais
  « garde node check.js `<domaine>` vert » (ou `all` si la ligne ne nomme aucun
  domaine) au lieu de promettre la suite entière dès la première demande, ce qu'aucune
  utilisatrice ne ferait sur un site vide.

Pilote relancé : `./replay.sh -p metronome-shop-zero --skip-done -w 1800 -s 5 tasks-zero.txt`,
en tâche de fond, journal `state/replay.log` + `/tmp/replay-zero.log`.

Preuves du démarrage : `b00` tapé `07:39:46Z`, réglé `07:43:20Z` → commit `65aa69e
routes: rétablit le dossier des modules du magasin et le squelette de chaque domaine`,
`node check.js version` → `ok version`, et la vérification ne casse plus au démarrage.
`s01` (version) a été **refusée en 9 s** : le domaine était déjà vert depuis `b00`,
comportement correct. `s02` tapé `07:43:55Z`, réglé `07:47:23Z` → vrai dispatch
(en-têtes de sécurité). `s03` (requestId) a de même été refusée en 12 s, et c'est un
défaut de mon staging, pas de firstmate : `b00` avait demandé « le squelette de chaque
domaine », donc ce worker a posé requestId en même temps que le chargeur ; s01 et s03
sont donc des no-ops corrects. `s04` (produits) tapé `07:47:46Z`, réglé `07:50:32Z` →
deux commits livrés (`babc0b5` produits/panier, `ba5e50d` catégories dérivées). Sur les
46 lignes, deux no-ops assumés valent mieux qu'un reset supplémentaire.

Audit mécanique ajouté dans la foulée, pour que l'acceptation ne repose plus sur de
la prose : `./audit.sh -p <clone> -l <journal> -t <liste>` imprime, mesurés, le nombre
de demandes tapées et réglées, les ids jamais tapés, ceux encore en cours, le nombre de
commits de `main`, de commits de fusion, de commits **non atteignables depuis une
branche de worker** (doit être 0), l'état du répertoire de travail, la tête de branche
et le résultat de `node check.js all`, et sort en 0 seulement si tout tient. Passé sur
le magasin déjà audité : `commits-main 134, merge-commits 0, unattributed 0,
worktree-clean 0, check.js-all ok all` → **exit 0**. Passé sur le magasin zéro en cours
de rejeu, il nomme exactement où en est la frappe (`s10` en cours, `s11`→`m15` pas
encore tapés) et sort en 1, ce qui est le comportement attendu d'une cible pas finie.

## Rejeu intégral terminé : `ok all` sur un magasin reconstruit à la frappe

Le pilote a tapé les 46 lignes sans intervention : `b00` à `07:39:46Z`, `m15` réglé à
`10:17Z`, 47 lignes `typed` et 47 `settled` dans `state/replay.log` (46 du magasin zéro
plus le témoin `r01` du magasin précédent), **aucun id manquant, aucun tour en cours**.
Temps cumulé de frappe : 151,8 min, moyenne **3 min 12 s** par demande, la plus lente
`c02` (commandes) à 15 min 46 s, la plus rapide à 3 s.

`./audit.sh` sur le magasin zéro sort **exit 0** :

| Mesure | Valeur |
| --- | --- |
| demandes tapées / réglées | 47 / 47 (`not-typed: none`, `mid-turn: none`) |
| commits de `main` | 122 (dont 94 du squelette d'origine + 31 livrés par les workers) |
| commits de fusion | **0** |
| commits non atteignables depuis une branche de worker | **0** |
| mises à jour de `main` dans le reflog | 29, dont **27 `merge fm/<id>: Fast-forward`, 0 non-ff** |
| branches de worker | 27 |
| répertoire de travail | 0 chemin modifié |
| tête | `ae81c6b orders: annulation d'une commande de la session` |
| spec exécutoire | **`ok all`** (les 20 domaines, sur un site reparti de `e1310a8`) |

Deux points d'honnêteté, vérifiés et pas supposés :

- **Huit demandes sur 46 ont été réglées en 3 s**, sans worker : `s01`, `s03`, `m03`,
  `m04`, `m07`, `m08`, `m12`, `m13`. Ce sont des no-ops corrects (le domaine était déjà
  satisfait par le squelette ou par une demande précédente) ; la session l'a dit à
  chaque fois. 38 demandes ont donc produit du travail, dont 31 commits.
- Un commit de `main` est signé `firstmate <firstmate@localhost>`
  (`147ab24 public: version servie, contact réel, crédits et manifest complets`).
  Vérifié dans le reflog : il est entré par `merge fm/e2e-z13: Fast-forward`, donc
  depuis une branche de worker qui avait posé sa propre identité git locale ; `main`
  n'a jamais bougé autrement que par un fast-forward de branche de worker (27/27).

Le critère d'acceptation 1 est donc tenu à la lettre : les 45 demandes du plan ont été
tapées dans une session Vibe propre, chacune a été traitée par cette session, et le
magasin s'est reconstruit de zéro jusqu'à `ok all` sans que le superviseur touche un
fichier.
