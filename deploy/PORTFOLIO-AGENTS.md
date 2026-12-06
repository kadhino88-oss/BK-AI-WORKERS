# Six agents indépendants : pilote 24/7

Le fichier Compose optionnel ajoute six processus Docker supervisés, sans changer le
conteneur existant ni le déploiement automatique sur main. Chaque rôle a son verrou
et sa base SQLite persistante. Un verrou global limite la soumission à une mission
à la fois sur le moteur existant (les six processus restent vivants). Les missions
passent exclusivement par l'API authentifiée /api/public/v1/missions et ses quotas.
Aucun abonnement ou serveur nouveau n'est créé.

## Installation en observation, sans appel IA
Sur le VPS existant, après validation de la PR et vérification de la capacité :
1. Installer la configuration en dehors du dépôt : sudo install -d -m 700 /etc/bk-portfolio ;
   sudo install -m 600 deploy/portfolio-config.example.json /etc/bk-portfolio/config.json.
2. Conserver tous les fichiers Compose déjà utilisés par la production. Construire
   avec docker compose -f docker-compose.yml -f docker-compose.portfolio.yml --profile portfolio build
   puis lancer uniquement les six services :
   docker compose -f docker-compose.yml -f docker-compose.portfolio.yml --profile portfolio up -d --no-deps portfolio-alex portfolio-lucas portfolio-maya portfolio-noah portfolio-dario portfolio-yanis
   Ajouter le fichier docker-compose.search.yml si la production l'utilise.
3. Vérifier les six conteneurs, les fichiers heartbeat.json dans le volume portfolio_state
   et leur renouvellement toutes les 15 secondes. Observer au moins 24 h ; simuler
   un crash et vérifier le redémarrage automatique et la persistance.

Le mode observe ne lance aucune mission ni appel facturable. Les dix projets
sont enregistrés, désactivés tant que leurs comptes et permissions ne sont pas
vérifiés. Le statut observe ne signifie pas une mission réalisée.

## Activation contrôlée des missions
- Créer une clé API de compte BK-AI-WORKERS distincte par projet, avec accès
  réellement isolé, dans le tableau de bord existant. Ne jamais copier une clé dans
  Git, le chat ou les logs. Stocker les clés localement sous
  /etc/bk-portfolio/keys/<id>.key (permissions 600, répertoire 700).
- Vérifier côté serveur les droits, la facturation, le budget fournisseur, les
  connecteurs et l'absence de missions récurrentes équivalentes déjà actives.
  Désactiver les autorisations d'écriture automatiques pour les comptes pilotes.
  La consigne de lecture seule n'est PAS une barrière de sécurité : retirer les
  droits d'écriture au niveau des connecteurs. Sans cette vérification ne pas activer.
- Valider explicitement le budget, l'isolation des comptes et les permissions.
  Modifier config.json atomiquement : mode live, budget_and_permissions_verified
  true, enabled et isolated_account_verified true uniquement pour les projets
  contrôlés. Commencer par un seul projet et une mission quotidienne par agent
  (six appels maximum par tranche glissante de 24 h au total). Les clés distinctes
  ne prouvent pas à elles seules l'isolation : cette vérification est opérateur.
- Le moteur réel détermine le coût, la disponibilité des outils et la réussite.
  Vérifier les résultats de chaque rôle et les coûts réels. En mode live, les
  rapports d'analyse sont enregistrés dans la base de chaque rôle. Aucun envoi
  autonome, publication, modification de production ou paiement n'est autorisé
  par ce pilote. Une intégration de connecteurs à droits granulaires et un circuit
  d'approbation doivent précéder l'exécution de ces actions.

## Contrôles et retour arrière
- Créer /etc/bk-portfolio/STOP : aucun nouveau départ dès le prochain contrôle
  (15 secondes hors appel en cours). Cela n'annule pas une mission déjà reçue
  par le serveur ; arrêter ou révoquer côté serveur si nécessaire.
- paused_agents dans config.json permet de suspendre des rôles individuellement.
- Un appel ambigu après coupure est marqué unknown et n'est pas rejoué dans le
  même cycle. Contrôler les traces du serveur avant toute relance manuelle.
- Ne pas exposer le volume ni le répertoire de clés via HTTP. Les rapports
  peuvent contenir des données professionnelles. `deploy/backup.sh` inclut le
  volume `portfolio_state` s'il existe, mais les archives restent non chiffrées
  sur le même VPS. Avant production, prévoir une sauvegarde chiffrée hors serveur,
  une rétention et une procédure de suppression, puis tester la restauration.
- Arrêter les six services avec docker compose ... --profile portfolio stop
  portfolio-alex portfolio-lucas portfolio-maya portfolio-noah portfolio-dario portfolio-yanis.
  Ne pas utiliser down -v : ne pas supprimer les données historiques.
- Limites du pilote : pas de tableau de bord NOAH intégré, de gestion de file
  d'événements externe ou de garantie d'annulation des requêtes en cours.
  Pas de haute disponibilité en cas de panne complète du VPS. Les agents sont
  des services permanents qui attendent entre les missions, non une inférence
  continue. Le suivi et l'activation des connecteurs exigent la recette #26.

## Page de suivi
La page /agents.html (réservée à l'accès administrateur) affiche l'état, le dernier
signal et la dernière mission de chaque agent. L'application doit monter le volume en
lecture seule : ajouter dans le .env du serveur
COMPOSE_FILE=docker-compose.yml:docker-compose.portfolio.yml (plus docker-compose.search.yml
s'il est utilisé), sinon le déploiement automatique recrée l'application sans ce volume.
Puis relancer : docker compose up -d app.

Tests : python3 tests/test_portfolio_agents.py
