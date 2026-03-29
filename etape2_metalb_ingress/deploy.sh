#!/bin/bash
# =============================================================================
# deploy.sh - Déploiement complet WordPress + phpMyAdmin + MetalLB + Ingress
#
# Les YAMLs sont dans des fichiers séparés (plus de heredoc ici)
# Ce script gère uniquement :
#   - le pre-chargement des images dans minikube
#   - l'ordre de déploiement
#   - l'attente que chaque pod soit prêt avant de continuer
#   - les vérifications (MetalLB IP, etc.)
#
# Persistance :
#   - MySQL     : mysql-pvc.yaml     (2Gi)
#   - WordPress : wordpress-pvc.yaml (2Gi)
#   - phpMyAdmin : stateless (pas de PVC)
# =============================================================================

set -e  # Arrête le script si une commande échoue

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

log()  { echo -e "${GREEN}[OK]${NC} $1"; }
info() { echo -e "${YELLOW}[..] $1${NC}"; }
err()  { echo -e "${RED}[ERR]${NC} $1"; exit 1; }

# --- Attend que tous les pods d'un déploiement soient Running ---
wait_for_deployment() {
  local name=$1
  local timeout=180
  local elapsed=0
  info "Attente du déploiement '$name'..."
  until kubectl rollout status deployment/$name --timeout=10s &>/dev/null; do
    elapsed=$((elapsed + 10))
    if [ $elapsed -ge $timeout ]; then
      err "Timeout : '$name' non prêt après ${timeout}s"
    fi
    echo "  ... encore en cours ($elapsed s)"
    sleep 10
  done
  log "Déploiement '$name' prêt !"
}

# --- Pre-pull une image dans Docker VM puis la charge dans minikube ---
# → nécessaire car le DNS peut être cassé après reboot,
#   empêchant minikube de puller directement depuis Docker Hub
preload_image() {
  local image=$1
  info "Vérification image '$image'..."
  if minikube image ls 2>/dev/null | grep -q "${image%%:*}"; then
    log "Image '$image' déjà en cache minikube, skip."
    return
  fi
  docker pull "$image" || err "Impossible de puller '$image'"
  minikube image load "$image" || err "Impossible de charger '$image' dans minikube"
  log "Image '$image' chargée dans minikube"
}

# =============================================================================
# ÉTAPE 0 — Pre-chargement des images dans minikube
# =============================================================================
info "=== Pre-chargement des images ==="
preload_image "mysql:5.7"
preload_image "wordpress:latest"
preload_image "phpmyadmin/phpmyadmin:latest"
log "Toutes les images sont en cache minikube"

# =============================================================================
# ÉTAPE 1 — Nettoyage des anciens déploiements
# Les PVCs ne sont PAS supprimés → les données MySQL et WordPress sont conservées
# =============================================================================
info "=== Nettoyage des anciens déploiements ==="
kubectl delete deployment wordpress phpmyadmin mysql --ignore-not-found
kubectl delete svc wordpress phpmyadmin mysql --ignore-not-found
kubectl delete ingress wordpress-ingress --ignore-not-found
info "Attente suppression des pods (15s)..."
sleep 15
log "Nettoyage terminé (PVCs conservés)"

# =============================================================================
# ÉTAPE 2 — Création des PVCs (si non existants)
# kubectl apply = ne recrée pas si déjà existant → données préservées
# =============================================================================
info "=== Création des PVCs ==="
kubectl apply -f mysql-pvc.yaml
kubectl apply -f wordpress-pvc.yaml
kubectl get pvc

# =============================================================================
# ÉTAPE 3 — Déploiement MySQL
# MySQL doit être prêt avant WordPress qui en dépend pour sa DB
# =============================================================================
info "=== Déploiement MySQL ==="
kubectl apply -f mysql-deployment.yaml
kubectl apply -f mysql-service.yaml
wait_for_deployment mysql
info "Initialisation MySQL (20s)..."
sleep 20
log "MySQL prêt"

# =============================================================================
# ÉTAPE 4 — Déploiement WordPress
# =============================================================================
info "=== Déploiement WordPress ==="
kubectl apply -f wordpress-deployment.yaml
kubectl apply -f wordpress-service.yaml
wait_for_deployment wordpress
log "WordPress prêt"

# =============================================================================
# ÉTAPE 5 — Déploiement phpMyAdmin (stateless, pas de PVC)
# =============================================================================
info "=== Déploiement phpMyAdmin ==="
kubectl apply -f phpmyadmin-deployment.yaml
kubectl apply -f phpmyadmin-service.yaml
wait_for_deployment phpmyadmin
log "phpMyAdmin prêt"

# =============================================================================
# ÉTAPE 6 — MetalLB + Ingress
# =============================================================================
info "=== Application MetalLB + Ingress ==="
kubectl apply -f metallb.yaml
info "Attente assignation IP MetalLB (15s)..."
sleep 15

# Vérifie que MetalLB a bien assigné une IP au LoadBalancer ingress-nginx
EXTERNAL_IP=$(kubectl get svc ingress-nginx-controller -n ingress-nginx \
  -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null)
if [ -z "$EXTERNAL_IP" ]; then
  err "MetalLB n'a pas assigné d'IP au LoadBalancer ingress-nginx !"
fi
log "MetalLB OK → IP : $EXTERNAL_IP"

kubectl apply -f ingress.yaml
info "Attente synchronisation Ingress (10s)..."
sleep 10
log "Ingress appliqué"

# =============================================================================
# RÉCAP FINAL
# =============================================================================
echo ""
echo "=============================================="
echo -e "${GREEN}     DÉPLOIEMENT TERMINÉ AVEC SUCCÈS !${NC}"
echo "=============================================="
echo ""
echo "📦 Pods :"
kubectl get pods -n default
echo ""
echo "💾 Stockage (PVCs) :"
kubectl get pvc -n default
echo ""
echo "🌐 Services :"
kubectl get svc -n default
echo ""
echo "🔀 Ingress :"
kubectl get ingress -n default
echo ""
echo "🔗 Accès depuis l'hôte Windows :"
echo "   http://wordpress.local"
echo "   http://phpmyadmin.local"
echo ""
echo "🔑 Credentials phpMyAdmin :"
echo "   Serveur  : mysql"
echo "   Login    : wpuser      (ou root)"
echo "   Password : wppassword  (ou rootpassword pour root)"
echo ""
echo "⚠️  Vérifiez que votre hosts Windows contient :"
echo "   192.168.56.100 wordpress.local"
echo "   192.168.56.100 phpmyadmin.local"

