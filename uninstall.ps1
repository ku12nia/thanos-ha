# ==============================================================================
# Script: uninstall.ps1 (FULL CLEANUP + HIBERNATE / SCALE-DOWN MODE)
# Deskripsi: Automasi Cleanup atau Scale-Down/Up Lab Prometheus + Thanos +
#            MinIO + Grafana + Argo CD + Ingress-Nginx Controller
# Target: Docker Desktop Built-in Kubernetes
#
# Usage:
#   .\uninstall.ps1 -ScaleDown             -> Matikan semua pod (data & PVC aman)
#   .\uninstall.ps1 -ScaleUp               -> Nyalakan kembali semua pod lab
#   .\uninstall.ps1                        -> Hapus total semua resource lab
#   .\uninstall.ps1 -KeepIngressController -> Hapus lab tapi sisakan Ingress-Nginx
# ==============================================================================

param(
    [switch]$ScaleDown,
    [switch]$ScaleUp,
    [switch]$KeepIngressController
)

$ErrorActionPreference = "Continue"
$ProjectRoot = $PSScriptRoot
$EnvFile = Join-Path $ProjectRoot ".env"
$ManifestsDir = Join-Path $ProjectRoot "manifests"

function Write-Phase {
    param([string]$Message)
    Write-Host "`n==================================================================" -ForegroundColor Yellow
    Write-Host " $Message" -ForegroundColor Yellow
    Write-Host "==================================================================" -ForegroundColor Yellow
}

function Write-Step {
    param([string]$Message)
    Write-Host "[-] $Message" -ForegroundColor Cyan
}

# ==============================================================================
# PHASE 0: Load .env
# ==============================================================================
Write-Phase "PHASE 0: Load Konfigurasi .env"

if (-Not (Test-Path $EnvFile)) {
    Write-Error "File .env tidak ditemukan di $EnvFile."
    exit 1
}

Get-Content $EnvFile | ForEach-Object {
    $line = $_.Trim()
    if ($line -and -not $line.StartsWith("#") -and ($line -match '^[A-Za-z_][A-Za-z0-9_]*=(.*)$')) {
        $parts = $line -split "=", 2
        if ($parts.Length -eq 2) {
            $cleanVal = $parts[1].Trim().Trim('"').Trim("'")
            [Environment]::SetEnvironmentVariable($parts[0].Trim(), $cleanVal, "Process")
        }
    }
}

if ([string]::IsNullOrWhiteSpace($env:KUBE_CONTEXT))   { $env:KUBE_CONTEXT = "docker-desktop" }
if ([string]::IsNullOrWhiteSpace($env:NAMESPACE))      { $env:NAMESPACE = "monitoring" }
if ([string]::IsNullOrWhiteSpace($env:RELEASE_MINIO))  { $env:RELEASE_MINIO = "minio" }
if ([string]::IsNullOrWhiteSpace($env:RELEASE_PROM))   { $env:RELEASE_PROM = "kube-prom" }
if ([string]::IsNullOrWhiteSpace($env:RELEASE_THANOS)) { $env:RELEASE_THANOS = "thanos" }
if ([string]::IsNullOrWhiteSpace($env:PROM_REPLICAS))  { $env:PROM_REPLICAS = "1" }

kubectl config use-context $env:KUBE_CONTEXT 2>$null | Out-Null
Write-Step "Konfigurasi .env dimuat (Context: $env:KUBE_CONTEXT | Namespace: $env:NAMESPACE)."

# ==============================================================================
# MODE HIBERNATE: SCALE-DOWN (Matikan Pod Tanpa Hapus Bucket / PVC)
# ==============================================================================
if ($ScaleDown) {
    Write-Phase "MODE SCALE-DOWN: Menghentikan Semua Pod (Bucket & PVC Tetap Aman)"

    Write-Step "Scale-down Prometheus Custom Resource di '$env:NAMESPACE' ke 0..."
    kubectl patch prometheus --all -n $env:NAMESPACE --type='merge' -p '{"spec":{"replicas":0}}' 2>$null

    Write-Step "Scale-down semua Deployment & StatefulSet di '$env:NAMESPACE' ke 0..."
    kubectl scale deployment --all --replicas=0 -n $env:NAMESPACE 2>$null
    kubectl scale statefulset --all --replicas=0 -n $env:NAMESPACE 2>$null

    Write-Step "Scale-down Argo CD di 'argocd' ke 0..."
    kubectl scale deployment --all --replicas=0 -n argocd 2>$null
    kubectl scale statefulset --all --replicas=0 -n argocd 2>$null

    if (-Not $KeepIngressController) {
        Write-Step "Scale-down Ingress-Nginx Controller ke 0..."
        kubectl scale deployment --all --replicas=0 -n ingress-nginx 2>$null
    }

    Write-Host "`n[OK] Semua pod berhasil di-scale down ke 0! Bucket MinIO, PVC, dan config tetap aman." -ForegroundColor Green
    Write-Host "Gunakan '.\uninstall.ps1 -ScaleUp' untuk menyalakan kembali." -ForegroundColor Cyan
    exit 0
}

# ==============================================================================
# MODE WAKE-UP: SCALE-UP (Nyalakan Kembali Semua Pod)
# ==============================================================================
if ($ScaleUp) {
    Write-Phase "MODE SCALE-UP: Menghidupkan Kembali Semua Pod Lab"

    Write-Step "Scale-up Ingress-Nginx Controller..."
    kubectl scale deployment --all --replicas=1 -n ingress-nginx 2>$null

    Write-Step "Scale-up MinIO terlebih dahulu agar S3 siap..."
    kubectl scale deployment $env:RELEASE_MINIO --replicas=1 -n $env:NAMESPACE 2>$null
    kubectl rollout status deployment/$env:RELEASE_MINIO -n $env:NAMESPACE --timeout=120s 2>$null

    Write-Step "Scale-up Monitoring Stack (Prometheus, Grafana, Thanos)..."
    kubectl scale deployment --all --replicas=1 -n $env:NAMESPACE 2>$null
    kubectl scale statefulset --all --replicas=1 -n $env:NAMESPACE 2>$null
    kubectl patch prometheus --all -n $env:NAMESPACE --type='merge' -p "{`"spec`":{`"replicas`":$env:PROM_REPLICAS}}" 2>$null

    Write-Step "Scale-up Argo CD..."
    kubectl scale deployment --all --replicas=1 -n argocd 2>$null
    kubectl scale statefulset --all --replicas=1 -n argocd 2>$null

    Write-Host "`n[OK] Semua komponen lab sedang naik kembali! Cek status via 'kubectl get pods -A'." -ForegroundColor Green
    exit 0
}

# ==============================================================================
# PHASE 1: Uninstall Helm Releases (Monitoring & Argo CD)
# ==============================================================================
Write-Phase "PHASE 1: Uninstall Helm Releases (Monitoring & Argo CD)"

$Releases = @($env:RELEASE_THANOS, $env:RELEASE_PROM, $env:RELEASE_MINIO)
foreach ($release in $Releases) {
    if ($release) {
        $exists = helm list -n $env:NAMESPACE -q 2>$null | Where-Object { $_ -eq $release }
        if ($exists) {
            Write-Step "Menghapus Helm release '$release' di namespace '$env:NAMESPACE'..."
            helm uninstall $release -n $env:NAMESPACE --wait 2>$null
        } else {
            Write-Step "Helm release '$release' tidak ditemukan (dilewati)."
        }
    }
}

$argoExists = helm list -n argocd -q 2>$null | Where-Object { $_ -eq "argocd" }
if ($argoExists) {
    Write-Step "Menghapus Helm release 'argocd' di namespace 'argocd'..."
    helm uninstall argocd -n argocd --wait 2>$null
}

# ==============================================================================
# PHASE 2: Hapus Native Resources & Namespaces (Monitoring & Argo CD)
# ==============================================================================
Write-Phase "PHASE 2: Pembersihan Native Resources & Namespaces"

Write-Step "Menghapus MinIO, Ingress, Secret, dan PVC di '$env:NAMESPACE'..."
kubectl delete job minio-create-bucket -n $env:NAMESPACE --ignore-not-found 2>$null
kubectl delete deployment $env:RELEASE_MINIO -n $env:NAMESPACE --ignore-not-found 2>$null
kubectl delete service $env:RELEASE_MINIO -n $env:NAMESPACE --ignore-not-found 2>$null
kubectl delete ingress monitoring-ingress -n $env:NAMESPACE --ignore-not-found 2>$null
kubectl delete secret thanos-objstore-config -n $env:NAMESPACE --ignore-not-found 2>$null
kubectl delete pvc --all -n $env:NAMESPACE --ignore-not-found 2>$null

Write-Step "Menghapus namespace '$env:NAMESPACE' dan menunggu hingga tuntas..."
kubectl delete namespace $env:NAMESPACE --ignore-not-found 2>$null
kubectl wait --for=delete namespace/$env:NAMESPACE --timeout=120s 2>$null

Write-Step "Menghapus namespace 'argocd' dan menunggu hingga tuntas..."
kubectl delete ingress argocd-ingress -n argocd --ignore-not-found 2>$null
kubectl delete namespace argocd --ignore-not-found 2>$null
kubectl wait --for=delete namespace/argocd --timeout=120s 2>$null

# ==============================================================================
# PHASE 3: Hapus Cluster-Scoped Resources (CRDs, Webhooks, RBAC & Ingress-Nginx)
# ==============================================================================
Write-Phase "PHASE 3: Pembersihan CRDs, Cluster RBAC & Ingress-Nginx"

Write-Step "Menghapus CustomResourceDefinitions (CRD) Prometheus Operator..."
$PromCrds = kubectl get crd -o name 2>$null | Where-Object { $_ -match "monitoring\.coreos\.com" }
if ($PromCrds) {
    $PromCrds | ForEach-Object { kubectl delete $_ --ignore-not-found 2>$null }
}

Write-Step "Menghapus CRDs & Cluster RBAC Argo CD..."
$ArgoCrds = kubectl get crd -o name 2>$null | Where-Object { $_ -match "argoproj\.io" }
if ($ArgoCrds) {
    $ArgoCrds | ForEach-Object { kubectl delete $_ --ignore-not-found 2>$null }
}
kubectl delete clusterrole,clusterrolebinding -l app.kubernetes.io/part-of=argocd --ignore-not-found 2>$null

if (-Not $KeepIngressController) {
    Write-Step "Menghapus Ingress-Nginx Controller, Webhooks, dan Namespace 'ingress-nginx'..."
    helm uninstall ingress-nginx -n ingress-nginx --wait 2>$null
    kubectl delete validatingwebhookconfiguration ingress-nginx-admission --ignore-not-found 2>$null
    kubectl delete clusterrole,clusterrolebinding -l app.kubernetes.io/name=ingress-nginx --ignore-not-found 2>$null
    kubectl delete ingressclass nginx --ignore-not-found 2>$null
    kubectl delete namespace ingress-nginx --ignore-not-found 2>$null
    kubectl wait --for=delete namespace/ingress-nginx --timeout=120s 2>$null
} else {
    Write-Step "Melewati penghapusan Ingress-Nginx Controller (-KeepIngressController aktif)."
}

# ==============================================================================
# PHASE 4: Hapus Folder Generated Manifests Lokal
# ==============================================================================
Write-Phase "PHASE 4: Pembersihan Folder Generated Manifests"

if (Test-Path $ManifestsDir) {
    Write-Step "Menghapus direktori '$ManifestsDir'..."
    Remove-Item -Path $ManifestsDir -Recurse -Force
}

Write-Host "`nProses Uninstall Selesai! Cluster Docker Desktop Kubernetes kembali bersih." -ForegroundColor Green