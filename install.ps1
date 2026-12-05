# ==============================================================================
# Script: install.ps1
# Deskripsi: Automasi Setup Lab Prometheus + Thanos + MinIO + Grafana (Minikube)
# ==============================================================================

$ErrorActionPreference = "Stop"
$ProjectRoot = $PSScriptRoot
$EnvFile = Join-Path $ProjectRoot ".env"
$ManifestsDir = Join-Path $ProjectRoot "manifests"

function Write-Phase {
    param([string]$Message)
    Write-Host "`n==================================================================" -ForegroundColor Cyan
    Write-Host " $Message" -ForegroundColor Cyan
    Write-Host "==================================================================" -ForegroundColor Cyan
}

function Write-Step {
    param([string]$Message)
    Write-Host "[+] $Message" -ForegroundColor Green
}

# ==============================================================================
# PHASE 0: Load .env & Validasi Prasyarat Tools
# ==============================================================================
Write-Phase "PHASE 0: Load Konfigurasi .env & Validasi CLI"

if (-Not (Test-Path $EnvFile)) {
    throw "File .env tidak ditemukan di $EnvFile. Pastikan file .env sudah dibuat."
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

$RequiredTools = @("docker", "minikube", "kubectl", "helm")
foreach ($tool in $RequiredTools) {
    if (-Not (Get-Command $tool -ErrorAction SilentlyContinue)) {
        throw "Tool '$tool' tidak ditemukan di PATH. Harap install terlebih dahulu."
    }
}
Write-Step "Semua CLI (docker, minikube, kubectl, helm) tersedia."

# Cek apakah Docker Engine berjalan
docker info > $null 2>&1
if ($LASTEXITCODE -ne 0) {
    throw "Docker Desktop belum berjalan. Silakan jalankan Docker Desktop terlebih dahulu."
}
Write-Step "Docker Engine aktif."

# ==============================================================================
# PHASE 1: Inisialisasi Cluster Minikube & Namespace
# ==============================================================================
Write-Phase "PHASE 1: Inisialisasi Cluster Minikube ($env:MINIKUBE_PROFILE)"

$ProfileStatus = minikube status -p $env:MINIKUBE_PROFILE --format="{{.Host}}" 2>$null
if ($ProfileStatus -ne "Running") {
    Write-Step "Menjalankan Minikube profile '$env:MINIKUBE_PROFILE'..."
    minikube start -p $env:MINIKUBE_PROFILE --cpus=$env:MINIKUBE_CPUS --memory=$env:MINIKUBE_MEMORY
} else {
    Write-Step "Minikube profile '$env:MINIKUBE_PROFILE' sudah berstatus Running."
}

kubectl config use-context $env:MINIKUBE_PROFILE | Out-Null

$NsExists = kubectl get namespace $env:NAMESPACE --ignore-not-found
if (-Not $NsExists) {
    Write-Step "Membuat namespace '$env:NAMESPACE'..."
    kubectl create namespace $env:NAMESPACE
} else {
    Write-Step "Namespace '$env:NAMESPACE' sudah tersedia."
}

# ==============================================================================
# PHASE 2: Generate Manifests & Values YAML
# ==============================================================================
Write-Phase "PHASE 2: Generate Manifest YAML & Helm Values"

if (-Not (Test-Path $ManifestsDir)) {
    New-Item -ItemType Directory -Path $ManifestsDir | Out-Null
}

# 1. Secret Object Storage untuk Thanos
$ObjstoreSecretPath = Join-Path $ManifestsDir "thanos-objstore-secret.yaml"
$ObjstoreSecretContent = @"
apiVersion: v1
kind: Secret
metadata:
  name: thanos-objstore-config
  namespace: $env:NAMESPACE
type: Opaque
stringData:
  objstore.yml: |
    type: S3
    config:
      bucket: "$env:MINIO_BUCKET"
      endpoint: "$env:RELEASE_MINIO.$env:NAMESPACE.svc.cluster.local:9000"
      access_key: "$env:MINIO_ROOT_USER"
      secret_key: "$env:MINIO_ROOT_PASSWORD"
      insecure: true
"@
Set-Content -Path $ObjstoreSecretPath -Value $ObjstoreSecretContent -Encoding UTF8
Write-Step "Generated: $ObjstoreSecretPath"

# 2. Helm Values Kube-Prometheus Stack (HA + Thanos Sidecar)
$PromValuesPath = Join-Path $ManifestsDir "prom-values.yaml"
$PromValuesContent = @"
prometheus:
  prometheusSpec:
    replicas: 2
    retention: 6h
    replicaExternalLabelName: "replica"
    prometheusExternalLabelName: "cluster"
    externalLabels:
      cluster: "$env:MINIKUBE_PROFILE"
    thanos:
      objectStorageConfig:
        existingSecret:
          name: thanos-objstore-config
          key: objstore.yml
  thanosService:
    enabled: true
  thanosServiceMonitor:
    enabled: true
"@
Set-Content -Path $PromValuesPath -Value $PromValuesContent -Encoding UTF8
Write-Step "Generated: $PromValuesPath"

# 3. Helm Values Thanos (Query, Store Gateway, Compactor)
$ThanosValuesPath = Join-Path $ManifestsDir "thanos-values.yaml"
$ThanosValuesContent = @"
existingObjstoreSecret: "thanos-objstore-config"

query:
  enabled: true
  dnsDiscovery:
    enabled: true
    sidecarsService: "$env:RELEASE_PROM-kube-prometheus-thanos-discovery"
    sidecarsNamespace: "$env:NAMESPACE"

queryFrontend:
  enabled: false

storegateway:
  enabled: true

compactor:
  enabled: true
  retentionResolutionRaw: 30d
  retentionResolution5m: 90d
  retentionResolution1h: 1y
"@
Set-Content -Path $ThanosValuesPath -Value $ThanosValuesContent -Encoding UTF8
Write-Step "Generated: $ThanosValuesPath"

# ==============================================================================
# PHASE 3: Update Helm Repositories
# ==============================================================================
Write-Phase "PHASE 3: Konfigurasi Helm Repositories"

helm repo add minio https://charts.min.io/ --force-update
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts --force-update
helm repo add bitnami https://charts.bitnami.com/bitnami --force-update
helm repo update
Write-Step "Seluruh Helm repository berhasil diperbarui."

# ==============================================================================
# PHASE 4: Deploy MinIO & Secret Object Storage
# ==============================================================================
Write-Phase "PHASE 4: Deploy MinIO Object Storage & Secret"

helm upgrade --install $env:RELEASE_MINIO minio/minio `
    --namespace $env:NAMESPACE `
    --set rootUser=$env:MINIO_ROOT_USER `
    --set rootPassword=$env:MINIO_ROOT_PASSWORD `
    --set persistence.size=$env:MINIO_STORAGE_SIZE `
    --set "buckets[0].name=$env:MINIO_BUCKET" `
    --set "buckets[0].policy=none" `
    --set mode=standalone `
    --set resources.requests.memory=512Mi `
    --wait

kubectl apply -f $ObjstoreSecretPath
Write-Step "MinIO dan Secret 'thanos-objstore-config' siap digunakan."

# ==============================================================================
# PHASE 5: Deploy Kube-Prometheus Stack & Thanos Components
# ==============================================================================
Write-Phase "PHASE 5: Deploy Kube-Prometheus Stack & Thanos"

Write-Step "Installing Kube-Prometheus Stack (dengan 2 replika & Thanos Sidecar)..."
helm upgrade --install $env:RELEASE_PROM prometheus-community/kube-prometheus-stack `
    --namespace $env:NAMESPACE `
    -f $PromValuesPath `
    --wait --timeout 10m

Write-Step "Installing Thanos (Query, Store Gateway, Compactor)..."
helm upgrade --install $env:RELEASE_THANOS bitnami/thanos `
    --namespace $env:NAMESPACE `
    -f $ThanosValuesPath `
    --wait --timeout 10m

# ==============================================================================
# PHASE 6: Verifikasi Status & Ringkasan Akses
# ==============================================================================
Write-Phase "PHASE 6: Verifikasi Pod & Informasi Akses"

kubectl get pods -n $env:NAMESPACE

$GrafanaPassBytes = [System.Convert]::FromBase64String((kubectl get secret -n $env:NAMESPACE "$env:RELEASE_PROM-grafana" -o jsonpath="{.data.admin-password}"))
$GrafanaPass = [System.Text.Encoding]::UTF8.GetString($GrafanaPassBytes)

Write-Host "`nSetup Lab Thanos Selesai! Gunakan perintah berikut di terminal terpisah untuk akses UI:" -ForegroundColor Yellow
Write-Host "1. Thanos Query UI : kubectl port-forward -n $env:NAMESPACE svc/$env:RELEASE_THANOS-query 9090:9090"
Write-Host "2. Grafana UI      : kubectl port-forward -n $env:NAMESPACE svc/$env:RELEASE_PROM-grafana 3000:80 (User: admin | Pass: $GrafanaPass)"
Write-Host "3. MinIO Console   : kubectl port-forward -n $env:NAMESPACE svc/$env:RELEASE_MINIO-console 9001:9001 (User: $env:MINIO_ROOT_USER | Pass: $env:MINIO_ROOT_PASSWORD)"
Write-Host "`nURL Data Source Prometheus di Grafana: http://$env:RELEASE_THANOS-query.$env:NAMESPACE.svc.cluster.local:9090" -ForegroundColor Green