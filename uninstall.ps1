# ==============================================================================
# Script: uninstall-thanos-lab.ps1
# Deskripsi: Automasi Cleanup & Uninstall Lab Prometheus + Thanos + Grafana
# ==============================================================================

param(
    [switch]$DeleteCluster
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

$CurrentContext = kubectl config current-context 2>$null
if ($CurrentContext -ne $env:MINIKUBE_PROFILE) {
    kubectl config use-context $env:MINIKUBE_PROFILE 2>$null | Out-Null
}

$Releases = @($env:RELEASE_THANOS, $env:RELEASE_PROM, $env:RELEASE_MINIO)
foreach ($release in $Releases) {
    if ($release) {
        $exists = helm list -n $env:NAMESPACE -q | Where-Object { $_ -eq $release }
        if ($exists) {
            Write-Step "Menghapus Helm release '$release'..."
            helm uninstall $release -n $env:NAMESPACE --wait
        } else {
            Write-Step "Helm release '$release' tidak ditemukan (dilewati)."
        }
    }
}

# ==============================================================================
# PHASE 2: Hapus Secret, PVC, CRD Prometheus & Namespace
# ==============================================================================
Write-Phase "PHASE 2: Pembersihan Secret, PVC, CRD, dan Namespace"

Write-Step "Menghapus Secret 'thanos-objstore-config'..."
kubectl delete secret thanos-objstore-config -n $env:NAMESPACE --ignore-not-found

Write-Step "Menghapus seluruh PersistentVolumeClaim (PVC) di namespace '$env:NAMESPACE'..."
kubectl delete pvc --all -n $env:NAMESPACE --ignore-not-found

Write-Step "Menghapus namespace '$env:NAMESPACE'..."
kubectl delete namespace $env:NAMESPACE --ignore-not-found

Write-Step "Menghapus CustomResourceDefinitions (CRD) Prometheus Operator..."
$PromCrds = kubectl get crd -o name 2>$null | Where-Object { $_ -match "monitoring\.coreos\.com" }
if ($PromCrds) {
    $PromCrds | ForEach-Object { kubectl delete $_ --ignore-not-found }
}

# ==============================================================================
# PHASE 3: Hapus Generated Manifests Lokal
# ==============================================================================
Write-Phase "PHASE 3: Pembersihan Folder Generated Manifests"

if (Test-Path $ManifestsDir) {
    Write-Step "Menghapus direktori '$ManifestsDir'..."
    Remove-Item -Path $ManifestsDir -Recurse -Force
}

# ==============================================================================
# PHASE 4: Opsional - Hapus Minikube Profile
# ==============================================================================
if ($DeleteCluster) {
    Write-Phase "PHASE 4: Menghapus Cluster Minikube ($env:MINIKUBE_PROFILE)"
    Write-Step "Menjalankan minikube delete -p $env:MINIKUBE_PROFILE..."
    minikube delete -p $env:MINIKUBE_PROFILE
} else {
    Write-Host "`n[INFO] Cluster Minikube '$env:MINIKUBE_PROFILE' tetap dipertahankan." -ForegroundColor Green
    Write-Host "[INFO] Jalankan '.\uninstall.ps1 -DeleteCluster' jika ingin menghapus VM/container Minikube sepenuhnya." -ForegroundColor Green
}

Write-Host "`nProses Uninstall Selesai!" -ForegroundColor Yellow