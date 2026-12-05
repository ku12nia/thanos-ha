# ==============================================================================
# Script: uninstall.ps1
# Deskripsi: Automasi Cleanup & Uninstall Lab Prometheus + Thanos + MinIO + Grafana
# Target: Docker Desktop Built-in Kubernetes
# ==============================================================================

param(
    [switch]$RemoveIngressController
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
    if ($line -and -not $line.StartsWith("#")) {
        $parts = $line -split "=", 2
        if ($parts.Length -eq 2) {
            [Environment]::SetEnvironmentVariable($parts[0].Trim(), $parts[1].Trim(), "Process")
        }
    }
}
Write-Step "Variabel dari .env berhasil dimuat."

# ==============================================================================
# PHASE 1: Uninstall Helm Releases
# ==============================================================================
Write-Phase "PHASE 1: Uninstall Helm Releases di Namespace '$env:NAMESPACE'"

kubectl config use-context $env:KUBE_CONTEXT 2>$null | Out-Null

$Releases = @($env:RELEASE_THANOS, $env:RELEASE_PROM, $env:RELEASE_MINIO)
foreach ($release in $Releases) {
    if ($release) {
        $exists = helm list -n $env:NAMESPACE -q 2>$null | Where-Object { $_ -eq $release }
        if ($exists) {
            Write-Step "Menghapus Helm release '$release'..."
            helm uninstall $release -n $env:NAMESPACE --wait
        } else {
            Write-Step "Helm release '$release' tidak ditemukan (dilewati)."
        }
    }
}

# ==============================================================================
# PHASE 2: Hapus Native Resources (MinIO Deployment/Job/Svc, Ingress, Secret)
# ==============================================================================
Write-Phase "PHASE 2: Pembersihan Native Kubernetes Resources"

Write-Step "Menghapus MinIO Deployment, Service, dan Job..."
kubectl delete job minio-create-bucket -n $env:NAMESPACE --ignore-not-found
kubectl delete deployment $env:RELEASE_MINIO -n $env:NAMESPACE --ignore-not-found
kubectl delete service $env:RELEASE_MINIO -n $env:NAMESPACE --ignore-not-found

Write-Step "Menghapus Ingress 'monitoring-ingress'..."
kubectl delete ingress monitoring-ingress -n $env:NAMESPACE --ignore-not-found

Write-Step "Menghapus Secret 'thanos-objstore-config'..."
kubectl delete secret thanos-objstore-config -n $env:NAMESPACE --ignore-not-found

# ==============================================================================
# PHASE 3: Hapus PVC, Namespace & CRD Prometheus
# ==============================================================================
Write-Phase "PHASE 3: Pembersihan PVC, Namespace & CRD Prometheus"

Write-Step "Menghapus seluruh PersistentVolumeClaim (PVC) di namespace '$env:NAMESPACE'..."
kubectl delete pvc --all -n $env:NAMESPACE --ignore-not-found

Write-Step "Menghapus namespace '$env:NAMESPACE'..."
kubectl delete namespace $env:NAMESPACE --ignore-not-found

Write-Step "Menghapus CustomResourceDefinitions (CRD) Prometheus Operator..."
$PromCrds = kubectl get crd -o name 2>$null | Where-Object { $_ -match "monitoring\.coreos\.com" }
if ($PromCrds) {
    $PromCrds | ForEach-Object { kubectl delete $_ --ignore-not-found }
}

if ($RemoveIngressController) {
    Write-Step "Menghapus Ingress-Nginx Controller..."
    helm uninstall ingress-nginx -n ingress-nginx --wait 2>$null
    kubectl delete namespace ingress-nginx --ignore-not-found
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