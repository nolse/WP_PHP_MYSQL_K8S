# Projet Kubernetes — WordPress sans Helm

Déploiement d'un WordPress complet sur Kubernetes, **sans Helm**, en deux étapes progressives.
L'objectif est de comprendre les manifests Kubernetes (Deployment, Service, PVC, Ingress) en les écrivant à la main.

> **Environnement** : VM Vagrant + VirtualBox + Minikube (driver Docker)
> **OS hôte** : Windows
> **OS VM** : Ubuntu 22.04

---

## Sommaire

- [Prérequis](#prérequis)
- [Architecture](#architecture)
- [Étape 1 — Déploiement simple (NodePort)](#étape-1--déploiement-simple-nodeport)
- [Étape 2 — Déploiement avancé (MetalLB + Ingress)](#étape-2--déploiement-avancé-metallb--ingress)
- [Réseau et accès depuis l'hôte](#réseau-et-accès-depuis-lhôte)
- [Persistance des données](#persistance-des-données)
- [Dépannage](#dépannage)
- [Limitations (environnement DEV)](#limitations-environnement-dev)

---

## Prérequis

### Sur la machine hôte Windows

| Outil | Version testée | Lien |
|---|---|---|
| VirtualBox | 7.x | https://www.virtualbox.org |
| Vagrant | 2.x | https://www.vagrantup.com |
| Git | any | https://git-scm.com |

### Cloner le projet

```bash
git clone <url-du-repo>
cd <nom-du-repo>
```

### Démarrer la VM

```bash
# Crée et provisionne la VM (première fois : ~10 min)
# Le script install_minikube.sh installe automatiquement Docker, Minikube et kubectl
vagrant up

# Se connecter à la VM
vagrant ssh
```

La VM est configurée avec :
- **IP host-only** : `192.168.56.100` (accessible depuis Windows)
- **RAM** : 4096 Mo
- **CPU** : 2 cœurs
- **Minikube** : driver Docker (tourne dans un container Docker sur la VM)

---

## Architecture

### Étape 1 — Simple

```
Navigateur Windows
      │
      │ http://192.168.56.100:30007
      ▼
VM Vagrant (192.168.56.100)
      │  NodePort 30007
      ▼
WordPress Pod → MySQL Pod
```

### Étape 2 — Avancée

```
Navigateur Windows
      │
      │ http://wordpress.local
      │ http://phpmyadmin.local
      ▼
192.168.56.100 (VM Vagrant - enp0s8)
      │  DNAT iptables
      ▼
192.168.49.100 (MetalLB LoadBalancer IP)
      │
      ▼
ingress-nginx
      │
      ├── wordpress.local   → WordPress Pod → wordpress-pvc (2Gi)
      └── phpmyadmin.local  → phpMyAdmin Pod (stateless)
                                    │
                             MySQL Pod → mysql-pvc (2Gi)
```

---

## Étape 1 — Déploiement simple (NodePort)

Cette étape déploie MySQL et WordPress avec une exposition via NodePort.
Pas d'Ingress, pas de MetalLB — idéal pour comprendre les bases.

### Structure des fichiers

```
etape1/
├── mysql-deployment.yaml     # Déploiement MySQL 5.7 avec hostPath
├── mysql-service.yaml        # Service ClusterIP (interne au cluster)
├── wordpress-deployment.yaml # Déploiement WordPress avec hostPath
└── wordpress-service.yaml    # Service NodePort (port 30007)
```

### Déploiement

```bash
cd ~/WP_KUBERNETIES/etape1

# 1. Déploie MySQL en premier (WordPress en dépend)
kubectl apply -f mysql-deployment.yaml
kubectl apply -f mysql-service.yaml

# Attends que MySQL soit Running avant de continuer
kubectl get pods -w
# → Ctrl+C quand mysql-xxxx est 1/1 Running

# 2. Déploie WordPress
kubectl apply -f wordpress-deployment.yaml
kubectl apply -f wordpress-service.yaml
```

### Vérification

```bash
# Tous les pods doivent être Running
kubectl get pods

# Le service wordpress doit avoir le nodePort 30007
kubectl get svc
```

### Accès

Depuis le navigateur Windows :

```
http://192.168.56.100:30007
```

> Si tu vois la page d'installation WordPress → tout fonctionne ✅

### Concepts abordés

- **Deployment** : gère le cycle de vie des pods (création, restart, rolling update)
- **Service ClusterIP** : expose MySQL uniquement à l'intérieur du cluster
- **Service NodePort** : expose WordPress sur un port fixe de la VM (30007)
- **hostPath** : monte un dossier de la VM dans le pod pour persister les données
- **Variables d'environnement** : configure la connexion MySQL depuis WordPress

---

## Étape 2 — Déploiement avancé (MetalLB + Ingress)

Cette étape ajoute MetalLB (LoadBalancer), Ingress (routage HTTP par nom de domaine) et phpMyAdmin.
Un script automatise tout le déploiement.

### Structure des fichiers

```
etape2_metalb_ingress/
├── deploy.sh                  # Script de déploiement complet (à utiliser)
│                              # ↳ logique pure : ordre, attentes, vérifications
│                              # ↳ appelle tous les yamls ci-dessous
├── mysql-pvc.yaml             # PersistentVolumeClaim MySQL 2Gi
├── wordpress-pvc.yaml         # PersistentVolumeClaim WordPress 2Gi
├── mysql-deployment.yaml      # Déploiement MySQL avec PVC
├── mysql-service.yaml         # Service ClusterIP MySQL (interne cluster)
├── wordpress-deployment.yaml  # Déploiement WordPress avec PVC
├── wordpress-service.yaml     # Service NodePort WordPress
├── phpmyadmin-deployment.yaml # Déploiement phpMyAdmin (stateless)
├── phpmyadmin-service.yaml    # Service ClusterIP phpMyAdmin
├── metallb.yaml               # Pool d'IPs MetalLB + L2Advertisement
└── ingress.yaml               # Règles de routage HTTP par nom de domaine
```

### Prérequis étape 2

Activer les addons minikube nécessaires (à faire une seule fois) :

```bash
# Ingress controller nginx
minikube addons enable ingress

# MetalLB (LoadBalancer L2)
minikube addons enable metallb
```

### Déploiement automatisé

```bash
cd ~/WP_KUBERNETIES/etape2_metalb_ingress
bash deploy.sh
```

Le script gère uniquement la logique de déploiement — tout le YAML est dans des fichiers séparés. Il effectue dans l'ordre :

1. **Pre-chargement des images** dans le cache minikube (évite les `ImagePullBackOff` si DNS cassé après reboot)
2. **Nettoyage** des anciens déploiements (sans supprimer les PVCs → données préservées)
3. **Création des PVCs** via `mysql-pvc.yaml` et `wordpress-pvc.yaml` (`kubectl apply` = non destructif si déjà existants)
4. **Déploiement MySQL** + attente que le pod soit prêt + pause initialisation
5. **Déploiement WordPress** + attente
6. **Déploiement phpMyAdmin** + attente
7. **Application MetalLB** + vérification que l'IP est bien assignée
8. **Application de l'Ingress**
9. **Récap final** avec état de tous les pods, PVCs, services et credentials

### Configuration DNS sur Windows

Ajouter ces lignes dans `C:\Windows\System32\drivers\etc\hosts` **(en administrateur)** :

```
192.168.56.100 wordpress.local
192.168.56.100 phpmyadmin.local
```

### Accès

| Service | URL | Credentials |
|---|---|---|
| WordPress | http://wordpress.local | définis à la première connexion |
| phpMyAdmin | http://phpmyadmin.local | login: `wpuser` / mdp: `wppassword` |

> Pour un accès root phpMyAdmin : login `root` / mdp `rootpassword`

---

## Réseau et accès depuis l'hôte

### Pourquoi il faut des règles iptables

Minikube en driver Docker crée son propre réseau bridge interne (`192.168.49.0/24`).
MetalLB assigne des IPs dans ce réseau, invisible depuis Windows.
Il faut donc créer un pont entre l'interface host-only (`192.168.56.100`) et le LoadBalancer MetalLB (`192.168.49.100`).

### Règles iptables (configurées automatiquement au boot)

Ces règles sont persistées dans `/etc/iptables/rules.v4` et rechargées par le service `iptables-minikube` :

```bash
# DNAT : redirige le trafic HTTP entrant sur la VM vers MetalLB
sudo iptables -t nat -A PREROUTING -d 192.168.56.100 -p tcp --dport 80 -j DNAT --to-destination 192.168.49.100:80

# MASQUERADE : masque l'IP source pour que le retour passe par la VM
sudo iptables -t nat -A POSTROUTING -d 192.168.49.100 -p tcp --dport 80 -j MASQUERADE

# FORWARD : autorise le transit des paquets vers le réseau minikube
sudo iptables -I FORWARD -d 192.168.49.0/24 -j ACCEPT
sudo iptables -I FORWARD -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
```

### Services systemd configurés

Deux services systemd assurent le démarrage automatique :

```bash
# Démarre minikube au boot (en tant que vagrant)
sudo systemctl status minikube.service

# Restaure les règles iptables après minikube
sudo systemctl status iptables-minikube.service
```

### Fix DNS (si résolution DNS cassée après reboot)

Le DNS peut être cassé après reboot sur cette box. Le fichier `/etc/resolv.conf` est statique et verrouillé :

```bash
cat /etc/resolv.conf
# nameserver 8.8.8.8
# nameserver 1.1.1.1

# Vérifier que le fichier est bien verrouillé (attribut 'i')
lsattr /etc/resolv.conf
```

Si le DNS est cassé :
```bash
sudo chattr -i /etc/resolv.conf
sudo tee /etc/resolv.conf <<EOF
nameserver 8.8.8.8
nameserver 1.1.1.1
EOF
sudo chattr +i /etc/resolv.conf
```

---

## Persistance des données

### Étape 1 — hostPath

Les données sont stockées directement sur la VM dans des dossiers fixes :

| Donnée | Chemin sur la VM |
|---|---|
| MySQL | `/data/mysql` |
| WordPress | `/data/wordpress` |

> Les données survivent aux redémarrages de pods, mais pas à `vagrant destroy`.

### Étape 2 — PersistentVolumeClaim

Les données sont gérées par Kubernetes via des PVCs :

| Service | PVC | Taille |
|---|---|---|
| MySQL | `mysql-pvc` | 2Gi |
| WordPress | `wordpress-pvc` | 2Gi |
| phpMyAdmin | aucun (stateless) | — |

```bash
# Vérifier l'état des PVCs
kubectl get pvc

# Les PVCs survivent aux suppressions de deployments
# Le script deploy.sh ne les supprime jamais → données préservées
```

---

## Dépannage

### Pod en ImagePullBackOff

```bash
# Vérifie si l'image est en cache minikube
minikube image ls | grep <nom-image>

# Si absente, charge-la manuellement
docker pull <image>
minikube image load <image>

# Force l'utilisation du cache (ne pas re-puller)
kubectl patch deployment <nom> -p \
  '{"spec":{"template":{"spec":{"containers":[{"name":"<nom>","imagePullPolicy":"IfNotPresent"}]}}}}'
```

### Service LoadBalancer en \<pending\>

```bash
# Vérifie que MetalLB a un pool d'IPs configuré
kubectl get IPAddressPool -n metallb-system

# Si absent, applique metallb.yaml
kubectl apply -f etape2_metalb_ingress/metallb.yaml
```

### wordpress.local inaccessible depuis Windows

```bash
# 1. Vérifie que la VM répond
ping 192.168.56.100

# 2. Vérifie les règles iptables
sudo iptables -t nat -L -n | grep 192.168.49.100

# 3. Vérifie que minikube tourne
minikube status

# 4. Vérifie que les pods sont Running
kubectl get pods -A
```

### DNS cassé dans la VM

```bash
nslookup registry-1.docker.io
# Si timeout → appliquer le fix DNS ci-dessus
```

### Minikube ne démarre pas au boot

```bash
# Démarre manuellement
minikube start

# Vérifie le service systemd
sudo systemctl status minikube.service
sudo journalctl -u minikube.service -n 50
```

---

## Limitations (environnement DEV)

| Limitation | Risque | Solution en production |
|---|---|---|
| Mots de passe en clair dans les yamls | Fuite de credentials | Utiliser des `Secret` Kubernetes |
| 1 seul replica par service | Pas de haute disponibilité | `replicas: 3` + PodDisruptionBudget |
| imagePullPolicy: IfNotPresent | Image jamais mise à jour | Pipeline CI/CD avec tag versionné |
| hostPath en étape 1 | Données liées au node | PVC avec StorageClass (étape 2) |
| HTTP sans TLS | Trafic en clair | cert-manager + Let's Encrypt |
| DNS local via /etc/hosts | Manuel, non scalable | CoreDNS ou vrai serveur DNS |
| iptables manuel | Perdu au reboot si service KO | Service systemd (configuré ici) |

